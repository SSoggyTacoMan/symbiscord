#include "directsocket.h"

#include <cstring>

#include <QtCore/QCryptographicHash>
#include <QtCore/QUrl>
#include <QtNetwork/QSslSocket>

#include <zlib.h>

#include "native.h"
#include "wire.h"

// Keys a phone never shows. Dropped (at any depth) from messages over SLIM_ABOVE bytes.
static const char *const kDropKeys[] = {
    "presences", "merged_presences", "members", "emojis", "stickers", "soundboard_sounds",
    "guild_experiments", "experiments", "user_settings_proto", "sessions",
    "connected_accounts", "relationships", "notes", "tutorial", "consents",
    "guild_scheduled_events", "stage_instances", "threads", "voice_states",
    "embedded_activities", "activity_instances", "application_command_counters",
    "features", "geo_ordered_rtc_regions", "pending_payments", "user_guild_settings",
    "game_relationships", "friend_suggestion_count", "lazy_private_channels_marker"
};
static const int SLIM_ABOVE = 64 * 1024;
static const int MAX_HEADER = 16 * 1024;
static const int DELIVERY_BUDGET = 24 * 1024 * 1024;  // leave room in the 64 MiB heap for Qt and JS
static const int MAX_MESSAGE = 24 * 1024 * 1024;  // refuse anything bigger than this

// Case-insensitive membership in a comma-separated header value ("keep-alive, Upgrade").
static bool headerHasToken(const QByteArray &value, const char *token)
{
    const QByteArray wanted = QByteArray(token).toLower();
    const QList<QByteArray> parts = value.split(',');
    for (int i = 0; i < parts.size(); ++i)
        if (parts.at(i).trimmed().toLower() == wanted)
            return true;
    return false;
}

DirectSocket::DirectSocket(QObject *parent)
    : QObject(parent), m_socket(0), m_state(Idle), m_port(443), m_fragmentOpcode(0),
      m_zlib(false), m_z(0), m_closeReceived(false), m_peerCode(1005)
{
    m_handshakeTimer.setSingleShot(true);
    m_handshakeTimer.setInterval(20000);
    connect(&m_handshakeTimer, SIGNAL(timeout()), this, SLOT(onHandshakeTimeout()));
    m_closeTimer.setSingleShot(true);
    m_closeTimer.setInterval(3000);
    connect(&m_closeTimer, SIGNAL(timeout()), this, SLOT(onDisconnected()));
}

DirectSocket::~DirectSocket()
{
    resetInflate();
    delete m_socket;
}

void DirectSocket::resetInflate()
{
    if (m_z) {
        inflateEnd(m_z);
        delete m_z;
        m_z = 0;
    }
    m_zpending.clear();
}

void DirectSocket::open(const QString &url, const QString &origin)
{
    const bool wasConnected = isConnected();
    if (m_socket) {
        m_socket->disconnect(this);
        m_socket->abort();
        m_socket->deleteLater();
        m_socket = 0;
    }
    m_closeTimer.stop();
    resetInflate();
    m_in.clear();
    m_fragment.clear();
    m_fragmentOpcode = 0;
    m_lastError.clear();
    m_closeReceived = false;
    m_peerCode = 1005;
    m_peerReason.clear();

    const QUrl u(url);
    m_host = u.host();
    m_port = (quint16)u.port(443);
    m_origin = origin;
    m_resource = QString::fromLatin1(u.encodedPath());
    if (m_resource.isEmpty())
        m_resource = QLatin1String("/");
    if (u.hasQuery())
        m_resource += QLatin1Char('?') + QString::fromLatin1(u.encodedQuery());
    m_zlib = m_resource.contains(QLatin1String("compress=zlib-stream"));
    if (m_zlib) {
        m_z = new z_stream;
        std::memset(m_z, 0, sizeof(z_stream));
        if (inflateInit(m_z) != Z_OK) {
            delete m_z;
            m_z = 0;
            m_state = Done;
            if (wasConnected)
                emit connectedChanged();
            emit closed(-1, QLatin1String("zlib init failed"));
            return;
        }
    }

    m_socket = new QSslSocket(this);
    connect(m_socket, SIGNAL(encrypted()), this, SLOT(onEncrypted()));
    connect(m_socket, SIGNAL(readyRead()), this, SLOT(onReadyRead()));
    connect(m_socket, SIGNAL(sslErrors(QList<QSslError>)), this, SLOT(onSslErrors(QList<QSslError>)));
    connect(m_socket, SIGNAL(error(QAbstractSocket::SocketError)),
            this, SLOT(onError(QAbstractSocket::SocketError)));
    connect(m_socket, SIGNAL(disconnected()), this, SLOT(onDisconnected()));
    m_state = Connecting;
    m_handshakeTimer.start();
    if (wasConnected)
        emit connectedChanged();
    // Certificates are verified against the phone's CA store (Reborn ships current
    // roots). No exceptions: a bad certificate ends the connection.
    m_socket->connectToHostEncrypted(m_host, m_port);
}

void DirectSocket::onEncrypted()
{
    m_state = Handshake;
    QByteArray key;
    if (!Native::secureRandomBytes(16, &key)) {
        finish(-1, QLatin1String("no secure randomness for the handshake"));
        return;
    }
    m_key = key.toBase64();
    QByteArray req;
    req += "GET " + m_resource.toLatin1() + " HTTP/1.1\r\n";
    req += "Host: " + m_host.toLatin1() + "\r\n";
    req += "Upgrade: websocket\r\nConnection: Upgrade\r\n";
    req += "Sec-WebSocket-Key: " + m_key + "\r\n";
    req += "Sec-WebSocket-Version: 13\r\n";
    if (!m_origin.isEmpty())
        req += "Origin: " + m_origin.toLatin1() + "\r\n";
    const QByteArray ua = Native::userAgent();
    if (!ua.isEmpty())
        req += "User-Agent: " + ua + "\r\n";
    req += "Cache-Control: no-cache\r\nPragma: no-cache\r\n\r\n";
    m_socket->write(req);
}

void DirectSocket::onReadyRead()
{
    if (m_closeReceived) {
        m_socket->readAll();
        return;  // the close handshake is complete; only the socket drain remains
    }
    m_in += m_socket->readAll();
    if (m_state == Handshake) {
        const int end = m_in.indexOf("\r\n\r\n");
        if (end < 0) {
            if (m_in.size() > MAX_HEADER)
                finish(-1, QLatin1String("bad handshake"));
            return;
        }
        if (end > MAX_HEADER - 4) {
            finish(-1, QLatin1String("bad handshake"));
            return;
        }
        const QByteArray head = m_in.left(end);
        m_in.remove(0, end + 4);
        const QByteArray expected = QCryptographicHash::hash(
            m_key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11", QCryptographicHash::Sha1).toBase64();
        const QList<QByteArray> lines = head.split('\n');
        const QList<QByteArray> status = lines.isEmpty() ? QList<QByteArray>()
                                                        : lines.first().trimmed().split(' ');
        const bool upgraded = status.size() >= 2 && status.at(0).startsWith("HTTP/") &&
                        status.at(1) == "101";
        bool accepted = false, hasUpgrade = false, hasConnectionUpgrade = false;
        bool unsolicitedSelection = false;
        for (int i = 1; i < lines.size(); ++i) {
            const QByteArray line = lines.at(i).trimmed();
            const int colon = line.indexOf(':');
            if (colon < 0)
                continue;
            const QByteArray name = line.left(colon).trimmed().toLower();
            const QByteArray value = line.mid(colon + 1).trimmed().toLower();
            if (name == "sec-websocket-accept")
                accepted = line.mid(colon + 1).trimmed() == expected;
            else if (name == "upgrade")
                hasUpgrade = headerHasToken(value, "websocket");
            else if (name == "connection")
                hasConnectionUpgrade = headerHasToken(value, "upgrade");
            else if (name == "sec-websocket-extensions" || name == "sec-websocket-protocol")
                unsolicitedSelection = true;
        }
        if (!upgraded || !accepted || !hasUpgrade || !hasConnectionUpgrade || unsolicitedSelection) {
            finish(-1, QLatin1String("server refused the WebSocket: ") +
                           QString::fromLatin1(lines.isEmpty() ? QByteArray() : lines.first().trimmed()));
            return;
        }
        m_handshakeTimer.stop();
        m_state = Open;
        emit connectedChanged();
        emit opened();
    }
    if (m_state == Open || m_state == Closing)
        processFrames();
}

void DirectSocket::processFrames()
{
    for (;;) {
        ws_frame f;
        const int got = ws_parse_header((const unsigned char *)m_in.constData(), m_in.size(), &f);
        if (got < 0) {
            finish(1002, QLatin1String("protocol error"));
            return;
        }
        if (got == 0)
            return;
        if (f.opcode >= 8 && (!f.fin || f.length > 125)) {
            finish(1002, QLatin1String("bad control frame"));
            return;
        }
        if (f.length > (unsigned long long)MAX_MESSAGE) {
            finish(1009, QLatin1String("message too big"));
            return;
        }
        const int total = (int)(f.header + f.length);
        if (m_in.size() < total)
            return;
        QByteArray payload = m_in.mid((int)f.header, (int)f.length);
        m_in.remove(0, total);
        if (f.masked) {
            // RFC 6455 5.1: a client must fail the connection on a masked server frame.
            finish(1002, QLatin1String("masked server frame"));
            return;
        }
        if (m_state != Open && f.opcode < 8)
            continue;  // Closing: drain control frames, never deliver application data

        switch (f.opcode) {
        case WS_PING:
            sendFrame(WS_PONG, payload);
            break;
        case WS_PONG:
            break;
        case WS_CLOSE: {
            int code = 1005;
            QString reason;
            if (payload.size() >= 2) {
                code = ((unsigned char)payload.at(0) << 8) | (unsigned char)payload.at(1);
                reason = QString::fromUtf8(payload.mid(2));
            } else if (payload.size() == 1) {
                finish(1002, QLatin1String("bad close frame"));
                return;
            }
            m_closeReceived = true;
            m_peerCode = code;
            m_peerReason = reason;
            if (m_state == Open) {
                // Reply, then let the TLS socket drain the queued frame before it closes.
                if (!sendFrame(WS_CLOSE, payload.left(2)))
                    return;
                m_state = Closing;
                emit connectedChanged();
            }
            if (m_state == Closing && m_closeReceived && m_socket) {
                m_closeTimer.start();
                m_socket->disconnectFromHost();
            }
            return;
        }
        case WS_CONT:
            if (m_fragmentOpcode == 0) {
                finish(1002, QLatin1String("unexpected continuation frame"));
                return;
            }
            m_fragment += payload;
            if (m_fragment.size() > MAX_MESSAGE) {
                finish(1009, QLatin1String("message too big"));
                return;
            }
            if (f.fin) {
                payload.clear();
                deliver(m_fragment);
                m_fragment.clear();
                m_fragmentOpcode = 0;
            }
            break;
        case WS_TEXT:
        case WS_BINARY:
            if (m_fragmentOpcode != 0) {
                finish(1002, QLatin1String("new message before the final fragment"));
                return;
            }
            if (f.fin) {
                deliver(payload);
            } else {
                m_fragment = payload;
                m_fragmentOpcode = f.opcode;
            }
            break;
        default:
            finish(1002, QLatin1String("unknown opcode"));
            return;
        }
        if (m_state != Open && m_state != Closing)
            return;
    }
}

void DirectSocket::deliver(const QByteArray &payload)
{
    QByteArray text;
    if (m_zlib) {
        // zlib-stream: one long deflate stream; each gateway message ends with a sync
        // flush (00 00 FF FF). Buffer until we see it, then inflate what we have.
        if (m_zpending.size() + payload.size() > MAX_MESSAGE) {
            finish(1009, QLatin1String("message too big"));
            return;
        }
        m_zpending += payload;
        if (m_zpending.size() < 4 || !m_zpending.endsWith(QByteArray("\x00\x00\xff\xff", 4)))
            return;
        m_z->next_in = (Bytef *)m_zpending.data();
        m_z->avail_in = (uInt)m_zpending.size();
        char chunk[16384];
        for (;;) {
            m_z->next_out = (Bytef *)chunk;
            m_z->avail_out = sizeof(chunk);
            const int rc = inflate(m_z, Z_SYNC_FLUSH);
            if (rc != Z_OK && rc != Z_BUF_ERROR) {
                finish(1007, QLatin1String("bad compressed data"));
                return;
            }
            text.append(chunk, (int)(sizeof(chunk) - m_z->avail_out));
            if (text.size() > MAX_MESSAGE) {
                finish(1009, QLatin1String("message too big"));
                return;
            }
            if (m_z->avail_in == 0 && m_z->avail_out != 0)
                break;
            if (rc == Z_BUF_ERROR && m_z->avail_in == 0)
                break;
        }
        m_zpending.clear();
    } else {
        text = payload;
    }

    if (text.size() > SLIM_ABOVE) {
        const size_t n = json_drop_keys(text.data(), (size_t)text.size(), kDropKeys,
                                        sizeof(kDropKeys) / sizeof(kDropKeys[0]));
        if (n > 0)
            text.truncate((int)n);
        // n == 0: not JSON we understand; pass it on untouched and let JS decide.
    }
    // QByteArray can retain its original allocation after slimming. Count each
    // live backing buffer once, plus up to one UTF-16 code unit per UTF-8 byte.
    qint64 live = (qint64)m_in.capacity() + m_fragment.capacity()
                  + m_zpending.capacity() + text.capacity();
    if (payload.constData() != m_fragment.constData() && payload.constData() != text.constData())
        live += payload.capacity();
    if (m_fragment.constData() == text.constData())
        live -= text.capacity();
    if (live + 2LL * (text.size() + 1) > DELIVERY_BUDGET) {
        finish(1009, QLatin1String("message too big to deliver"));
        return;
    }
    emit message(QString::fromUtf8(text.constData(), text.size()));
}

void DirectSocket::send(const QString &text)
{
    if (m_state != Open)
        return;
    sendFrame(WS_TEXT, text.toUtf8());
}

bool DirectSocket::sendFrame(int opcode, const QByteArray &payload)
{
    if (!m_socket)
        return false;
    QByteArray maskBytes;
    if (!Native::secureRandomBytes(4, &maskBytes)) {
        finish(-1, QLatin1String("no secure randomness for the frame mask"));
        return false;
    }
    unsigned char mask[4];
    std::memcpy(mask, maskBytes.constData(), 4);
    unsigned char header[14];
    const size_t h = ws_client_header(header, opcode, (unsigned long long)payload.size(), mask);
    QByteArray frame((const char *)header, (int)h);
    QByteArray body = payload;
    ws_apply_mask((unsigned char *)body.data(), body.size(), mask, 0);
    frame += body;
    m_socket->write(frame);
    return true;
}

void DirectSocket::close(int code)
{
    if (m_state == Open) {
        QByteArray p;
        p.append((char)((code >> 8) & 0xff));
        p.append((char)(code & 0xff));
        if (!sendFrame(WS_CLOSE, p))
            return;
        m_state = Closing;
        emit connectedChanged();
        // The server answers with its own close and hangs up; don't wait forever.
        m_closeTimer.start();
    } else if (m_state == Connecting || m_state == Handshake) {
        finish(code, QLatin1String("closed"));
    }
}

void DirectSocket::onSslErrors(const QList<QSslError> &errors)
{
    // Never ignored: this connection carries your Discord token.
    m_lastError = errors.isEmpty() ? QLatin1String("TLS error") : errors.first().errorString();
}

void DirectSocket::onError(QAbstractSocket::SocketError error)
{
    if (error == QAbstractSocket::RemoteHostClosedError && m_closeReceived)
        return;  // disconnected() will report the peer's close code
    if (m_lastError.isEmpty() && m_socket)
        m_lastError = m_socket->errorString();
    finish(-1, m_lastError);
}

void DirectSocket::onDisconnected()
{
    if (m_closeReceived) {
        finish(m_peerCode, m_peerReason);
        return;
    }
    // No Close frame from the peer: an abrupt drop, even if we had started closing.
    finish(m_state == Closing ? 1006 : -1,
           m_lastError.isEmpty() ? QLatin1String("disconnected") : m_lastError);
}

void DirectSocket::onHandshakeTimeout()
{
    if (m_state == Connecting || m_state == Handshake)
        finish(-1, QLatin1String("timed out connecting"));
}

void DirectSocket::finish(int code, const QString &reason)
{
    if (m_state == Done || m_state == Idle)
        return;
    const bool wasConnected = m_state == Open;
    m_state = Done;
    m_handshakeTimer.stop();
    m_closeTimer.stop();
    if (m_socket) {
        m_socket->disconnect(this);
        m_socket->abort();
        m_socket->deleteLater();
        m_socket = 0;
    }
    resetInflate();
    if (wasConnected)
        emit connectedChanged();
    emit closed(code, reason);
}
