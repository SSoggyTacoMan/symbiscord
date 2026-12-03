// `native`: the C++ helpers QML can't do itself. Exposed as a context property.
//
//  - Browser-style headers for Discord (QML's XMLHttpRequest may not set User-Agent,
//    Referer, Origin or Sec-*): the network manager adds them to discord.com requests.
//  - Which host the relay's trust-on-first-use certificate pin applies to (only that one).
//  - Direct mode's QR sign-in crypto (RSA-2048 keygen on a worker thread, OAEP decrypt).
//  - Secure random bytes from the OS.

#ifndef SYMBISCORD_NATIVE_H
#define SYMBISCORD_NATIVE_H

#include <QtCore/QByteArray>
#include <QtCore/QList>
#include <QtCore/QMutex>
#include <QtCore/QObject>
#include <QtCore/QPair>
#include <QtCore/QString>
#include <QtCore/QThread>
#include <QtCore/QVariant>

struct ra_key;

class KeygenThread : public QThread
{
    Q_OBJECT
public:
    explicit KeygenThread(QObject *parent = 0) : QThread(parent), key(0) {}
    ra_key *key;
protected:
    void run();
};

class Native : public QObject
{
    Q_OBJECT
public:
    explicit Native(QObject *parent = 0);
    ~Native();

    // ---- used from C++ (network manager, sockets, image provider) ----
    static bool secureRandomBytes(int n, QByteArray *out);  // false: no entropy, never guesses
    static QByteArray userAgent();
    static QList<QPair<QByteArray, QByteArray> > discordHeaders();
    static bool isDiscordHost(const QString &host);
    static bool isDiscordCdn(const QString &host);
    static bool isRelayHost(const QString &host, int port);
    static QString qrText();

    // ---- QML ----
    // headers: {"User-Agent": ..., "Referer": ..., ...}. Applied to discord.com requests.
    Q_INVOKABLE void setDiscordHeaders(const QVariantMap &headers);
    // The relay's https URL; its certificate may be pinned on first use. "" = none.
    Q_INVOKABLE void setRelayUrl(const QString &url);
    Q_INVOKABLE QString randomHex(int bytes);

    // QR sign-in. raPrepare() generates a key on a worker thread (tens of seconds on an
    // N8) and emits raReady; the key is kept and reused until raForget().
    Q_INVOKABLE void raPrepare();
    Q_INVOKABLE bool raHasKey() const { return m_key != 0; }
    Q_INVOKABLE QString raPublicKey() const { return m_spki; }       // base64 DER SPKI
    Q_INVOKABLE QString raFingerprint() const { return m_fingerprint; } // base64url sha256
    Q_INVOKABLE QString raDecryptBase64Url(const QString &b64);    // "" on failure
    Q_INVOKABLE QString raDecryptText(const QString &b64);         // "" on failure
    Q_INVOKABLE void raForget();
    Q_INVOKABLE void setQrText(const QString &text);               // drawn by image://symbiscord/qr/...

signals:
    void raReady();
    void raFailed(const QString &reason);

private slots:
    void keygenDone();

private:
    QByteArray decrypt(const QString &b64, bool *ok);

    KeygenThread *m_thread;
    ra_key *m_key;
    QString m_spki;
    QString m_fingerprint;
};

#endif
