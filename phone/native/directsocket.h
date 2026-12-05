// A WebSocket client for QML (Qt 4 has none), used by direct mode for Discord's gateway
// and its QR sign-in gateway. Also handles Discord's `compress=zlib-stream` transport and
// slims huge messages (READY, big GUILD_CREATEs) before they reach the JS engine.
//
// QML:  DirectSocket { onOpened: ...; onMessage: ...(text); onClosed: ...(code, reason) }
//       socket.open("wss://gateway.discord.gg/?v=9&encoding=json&compress=zlib-stream", "")

#ifndef SYMBISCORD_DIRECTSOCKET_H
#define SYMBISCORD_DIRECTSOCKET_H

#include <QtCore/QByteArray>
#include <QtCore/QObject>
#include <QtCore/QString>
#include <QtCore/QTimer>
#include <QtNetwork/QAbstractSocket>
#include <QtNetwork/QSslError>

class QSslSocket;
struct z_stream_s;

class DirectSocket : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool connected READ isConnected NOTIFY connectedChanged)
public:
    explicit DirectSocket(QObject *parent = 0);
    ~DirectSocket();

    bool isConnected() const { return m_state == Open; }

    // url: wss://host[:port]/path?query. A `compress=zlib-stream` query turns on inflate.
    // origin: sent as the Origin header when not empty.
    Q_INVOKABLE void open(const QString &url, const QString &origin);
    Q_INVOKABLE void send(const QString &text);
    Q_INVOKABLE void close(int code);

signals:
    void opened();
    void message(const QString &text);
    void closed(int code, const QString &reason);   // code -1: network/TLS error
    void connectedChanged();

private slots:
    void onEncrypted();
    void onReadyRead();
    void onSslErrors(const QList<QSslError> &errors);
    void onError(QAbstractSocket::SocketError error);
    void onDisconnected();
    void onHandshakeTimeout();

private:
    enum State { Idle, Connecting, Handshake, Open, Closing, Done };

    void processFrames();
    void deliver(const QByteArray &payload);
    bool sendFrame(int opcode, const QByteArray &payload);
    void finish(int code, const QString &reason);
    void resetInflate();

    QSslSocket *m_socket;
    State m_state;
    QString m_host;
    quint16 m_port;
    QString m_resource;     // path + query
    QString m_origin;
    QByteArray m_key;       // Sec-WebSocket-Key we sent
    QByteArray m_in;        // unparsed bytes from the socket
    QByteArray m_fragment;  // payload of a fragmented message so far
    int m_fragmentOpcode;   // 0 = no fragmented message in progress
    bool m_zlib;
    z_stream_s *m_z;
    QByteArray m_zpending;  // zlib-stream bytes until a 00 00 FF FF flush marker
    QString m_lastError;
    bool m_closeReceived;   // peer sent a Close frame (its code/reason are below)
    int m_peerCode;
    QString m_peerReason;
    QTimer m_handshakeTimer;
    QTimer m_closeTimer;     // gives up waiting for the server's close reply
};

#endif
