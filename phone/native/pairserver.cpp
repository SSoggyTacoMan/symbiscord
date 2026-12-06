#include "pairserver.h"
#include "native.h"

#include <QtCore/QTimer>
#include <QtCore/QUrl>
#include <QtNetwork/QHostAddress>
#include <QtNetwork/QNetworkInterface>
#include <QtNetwork/QTcpSocket>

static const quint16 PAIR_PORT = 8686;
static const int MAX_REQUEST = 16 * 1024;   // a token is ~72 chars; this is plenty
static const int MAX_MISSES = 5;
static const int LIFETIME_MS = 10 * 60 * 1000;
static const int CLIENT_MS = 15 * 1000;

PairServer::PairServer(QObject *parent)
    : QObject(parent), m_expiry(new QTimer(this)), m_misses(0)
{
    m_expiry->setSingleShot(true);
    connect(m_expiry, SIGNAL(timeout()), this, SLOT(expire()));
    connect(&m_server, SIGNAL(newConnection()), this, SLOT(accept()));
}

PairServer::~PairServer()
{
    // No signals from here on: sockets are our children and are deleted by ~QObject,
    // after it has dropped their connections to us.
    m_expiry->stop();
    m_server.close();
}

QString PairServer::localAddress()
{
    // The WLAN address other devices can reach: first non-loopback IPv4.
    QList<QHostAddress> all = QNetworkInterface::allAddresses();
    for (int i = 0; i < all.size(); ++i) {
        const QHostAddress &a = all.at(i);
        if (a.protocol() != QAbstractSocket::IPv4Protocol) continue;
        if (a == QHostAddress(QHostAddress::LocalHost)) continue;
        const QString s = a.toString();
        if (s.startsWith(QLatin1String("127.")) || s.startsWith(QLatin1String("169.254."))) continue;
        return s;
    }
    return QString();
}

void PairServer::start()
{
    stop();
    m_error.clear();
    m_misses = 0;

    QByteArray rnd;
    if (!Native::secureRandomBytes(4, &rnd) || rnd.size() < 4) {
        m_error = QLatin1String("No secure randomness on this phone.");
        emit changed();
        return;
    }
    quint32 n = ((quint32)(uchar)rnd[0] << 24) | ((quint32)(uchar)rnd[1] << 16)
              | ((quint32)(uchar)rnd[2] << 8) | (quint32)(uchar)rnd[3];
    m_code = QString::number(100000 + n % 900000);

    const QString host = localAddress();
    if (host.isEmpty()) {
        m_error = QLatin1String("Connect to a WLAN first: the computer has to be on the same network.");
        emit changed();
        return;
    }
    if (!m_server.listen(QHostAddress(host), PAIR_PORT)) {   // the WLAN address only, not every interface
        m_error = QLatin1String("Couldn't open port 8686: ") + m_server.errorString();
        emit changed();
        return;
    }
    m_url = QLatin1String("http://") + host + QLatin1Char(':') + QString::number(PAIR_PORT)
          + QLatin1Char('/') + m_code;
    m_expiry->start(LIFETIME_MS);
    emit changed();
}

void PairServer::stop()
{
    m_expiry->stop();
    if (m_server.isListening()) m_server.close();
    QList<QObject *> clients = m_buffers.keys();
    m_buffers.clear();
    for (int i = 0; i < clients.size(); ++i) clients.at(i)->deleteLater();
    const bool had = !m_url.isEmpty();
    m_url.clear();
    m_code.clear();
    if (had) emit changed();
}

void PairServer::expire()
{
    stop();
    m_error = QLatin1String("The page closed after 10 minutes. Open it again to continue.");
    emit changed();
}

void PairServer::accept()
{
    while (m_server.hasPendingConnections()) {
        QTcpSocket *s = m_server.nextPendingConnection();
        if (!s) break;
        if (m_buffers.size() >= 4) {          // a phone page needs one connection, not many
            s->abort();
            s->deleteLater();
            continue;
        }
        s->setParent(this);                     // not the server's: see ~PairServer
        m_buffers.insert(s, QByteArray());
        connect(s, SIGNAL(readyRead()), this, SLOT(readClient()));
        connect(s, SIGNAL(disconnected()), this, SLOT(dropClient()));
        QTimer *t = new QTimer(s);              // dies with the socket
        t->setSingleShot(true);
        connect(t, SIGNAL(timeout()), s, SLOT(deleteLater()));
        connect(s, SIGNAL(destroyed(QObject*)), this, SLOT(dropClient()));
        t->start(CLIENT_MS);
    }
}

void PairServer::dropClient()
{
    QObject *o = sender();
    if (!o) return;
    m_buffers.remove(o);
    QTcpSocket *s = qobject_cast<QTcpSocket *>(o);
    if (s && s->state() == QAbstractSocket::UnconnectedState) s->deleteLater();
}

void PairServer::readClient()
{
    QTcpSocket *s = qobject_cast<QTcpSocket *>(sender());
    if (!s || !m_buffers.contains(s)) return;
    QByteArray &buf = m_buffers[s];
    buf += s->readAll();
    if (buf.size() > MAX_REQUEST) {
        respond(s, 413, page(QLatin1String("That was too much text."), false));
        return;
    }
    const int headEnd = buf.indexOf("\r\n\r\n");
    if (headEnd < 0) return;                  // headers not complete yet

    const QByteArray head = buf.left(headEnd);
    const QList<QByteArray> lines = head.split('\n');
    const QList<QByteArray> req = lines.value(0).trimmed().split(' ');
    if (req.size() < 2) {
        respond(s, 400, page(QString(), false));
        return;
    }
    int length = 0;
    for (int i = 1; i < lines.size(); ++i) {
        const QByteArray l = lines.at(i).trimmed();
        if (l.toLower().startsWith("content-length:")) length = l.mid(15).trimmed().toInt();
    }
    if (length < 0 || length > MAX_REQUEST) {
        respond(s, 413, page(QLatin1String("That was too much text."), false));
        return;
    }
    const QByteArray body = buf.mid(headEnd + 4);
    if (body.size() < length) return;          // wait for the rest of the body
    handle(s, req.at(0), req.at(1), body.left(length));
}

static QString formValue(const QByteArray &body, const char *name)
{
    const QList<QByteArray> pairs = body.split('&');
    for (int i = 0; i < pairs.size(); ++i) {
        const int eq = pairs.at(i).indexOf('=');
        if (eq < 0 || pairs.at(i).left(eq) != name) continue;
        QByteArray v = pairs.at(i).mid(eq + 1);
        v.replace('+', ' ');
        return QUrl::fromPercentEncoding(v).trimmed();
    }
    return QString();
}

void PairServer::handle(QTcpSocket *s, const QByteArray &method, const QByteArray &path, const QByteArray &body)
{
    QByteArray p = path;
    const int q = p.indexOf('?');
    if (q >= 0) p = p.left(q);
    if (p == "/favicon.ico") {
        respond(s, 404, QByteArray());
        return;
    }
    if (m_code.isEmpty() || p != "/" + m_code.toLatin1()) {
        respond(s, 404, page(QLatin1String("Check the address: it's shown on the phone."), false));
        if (++m_misses >= MAX_MISSES) {
            stop();
            m_error = QLatin1String("Too many wrong addresses: the page was closed. Open it again.");
            emit changed();
        }
        return;
    }
    if (method == "GET") {
        respond(s, 200, page(QString(), false));
        return;
    }
    if (method != "POST") {
        respond(s, 405, page(QString(), false));
        return;
    }
    const QString token = formValue(body, "token");
    if (token.isEmpty()) {
        respond(s, 200, page(QLatin1String("Paste the token first."), false));
        return;
    }
    respond(s, 200, page(QLatin1String("Sent to your phone. Look at it now; you can close this page."), true));
    stop();                                    // one token per page: a second POST finds nothing
    emit tokenReceived(token);
}

void PairServer::respond(QTcpSocket *s, int status, const QByteArray &html)
{
    const char *reason = status == 200 ? "OK" : status == 404 ? "Not Found" : status == 413 ? "Too Large"
                       : status == 405 ? "Method Not Allowed" : "Bad Request";
    QByteArray out = "HTTP/1.0 " + QByteArray::number(status) + ' ' + reason + "\r\n"
                     "Content-Type: text/html; charset=utf-8\r\n"
                     "Cache-Control: no-store\r\n"
                     "Referrer-Policy: no-referrer\r\n"
                     "X-Frame-Options: DENY\r\n"
                     "Connection: close\r\n"
                     "Content-Length: " + QByteArray::number(html.size()) + "\r\n\r\n" + html;
    m_buffers.remove(s);
    disconnect(s, SIGNAL(readyRead()), this, SLOT(readClient()));
    s->write(out);
    s->disconnectFromHost();                  // emits disconnected once the bytes are out
}

QByteArray PairServer::page(const QString &notice, bool done) const
{
    QString n = notice;
    n.replace(QLatin1Char('&'), QLatin1String("&amp;")).replace(QLatin1Char('<'), QLatin1String("&lt;"));
    QString html = QLatin1String(
        "<!DOCTYPE html><html><head><meta charset=\"utf-8\">"
        "<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">"
        "<title>Symbiscord sign-in</title><style>"
        "body{background:#313338;color:#dbdee1;font:16px sans-serif;margin:0;padding:24px}"
        "main{max-width:460px;margin:auto}h1{color:#fff;font-size:22px}"
        "input{width:100%;box-sizing:border-box;padding:12px;font-size:16px;border:0;border-radius:6px;"
        "background:#1e1f22;color:#fff}button{margin-top:12px;width:100%;padding:12px;font-size:16px;"
        "border:0;border-radius:6px;background:#5865f2;color:#fff}p.n{color:#f0b232}small{color:#949ba4}"
        "</style></head><body><main><h1>Sign in to Symbiscord</h1>");
    if (!n.isEmpty()) html += QLatin1String("<p class=\"n\">") + n + QLatin1String("</p>");
    if (!done) {
        html += QLatin1String(
            "<form method=\"post\" autocomplete=\"off\">"
            "<input name=\"token\" type=\"password\" placeholder=\"Paste your Discord token\" autofocus>"
            "<button type=\"submit\">Send to my phone</button></form>"
            "<p><small>The token goes straight to the phone on this network. "
            "Anyone with your token can use your account: only paste it on your own devices. "
            "Signing in as yourself in a third-party app breaks Discord's rules and can get the account banned.</small></p>");
    }
    html += QLatin1String("</main></body></html>");
    return html.toUtf8();
}
