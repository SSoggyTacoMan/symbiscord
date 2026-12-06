// PairServer: sign in from a computer, like Discord's Wear OS app.
//
// The phone listens on the WLAN (port 8686) and shows an address such as
// http://192.168.1.23:8686/482913. Opening it on a computer or another phone on the same
// network gives a one-field page; the token pasted there comes back to QML through
// tokenReceived(), which signs in the same way as the token field on the phone.
//
// Only one page is served: /<code>, with a random 6-digit code that changes each start,
// so someone else on the network can't push a token without seeing this phone's screen.
// Five wrong paths stop the server, and so does the first token: a failed sign-in opens a
// fresh page with a new code (LoginPage). It listens on the WLAN address only.
//
// The token crosses the WLAN as plain HTTP. Anyone who can sniff that network could read
// it, so this is for a network you trust (your home WLAN with WPA2), never public Wi-Fi.
// Encrypting on the page isn't possible: browsers only give WebCrypto to https pages,
// and the phone has no certificate a computer would trust. The QR code and the token
// field on the phone don't have this exposure.

#ifndef SYMBISCORD_PAIRSERVER_H
#define SYMBISCORD_PAIRSERVER_H

#include <QtCore/QHash>
#include <QtCore/QObject>
#include <QtCore/QString>
#include <QtNetwork/QTcpServer>

class QTcpSocket;
class QTimer;

class PairServer : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool running READ running NOTIFY changed)
    Q_PROPERTY(QString url READ url NOTIFY changed)
    Q_PROPERTY(QString error READ error NOTIFY changed)
public:
    explicit PairServer(QObject *parent = 0);
    ~PairServer();

    bool running() const { return m_server.isListening(); }
    QString url() const { return m_url; }
    QString error() const { return m_error; }

    Q_INVOKABLE void start();
    Q_INVOKABLE void stop();

signals:
    void changed();
    void tokenReceived(const QString &token);

private slots:
    void accept();
    void readClient();
    void dropClient();
    void expire();

private:
    void respond(QTcpSocket *s, int status, const QByteArray &html);
    void handle(QTcpSocket *s, const QByteArray &method, const QByteArray &path, const QByteArray &body);
    static QString localAddress();
    QByteArray page(const QString &notice, bool done) const;

    QTcpServer m_server;
    QTimer *m_expiry;
    QHash<QObject *, QByteArray> m_buffers;  // requests still being read
    QString m_code;
    QString m_url;
    QString m_error;
    int m_misses;
};

#endif
