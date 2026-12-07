// `native`: the C++ helpers QML can't do itself. Exposed as a context property.
//
//  - Browser-style headers for Discord (QML's XMLHttpRequest may not set User-Agent,
//    Referer, Origin or Sec-*): the network manager adds them to discord.com requests.
//  - Which host the relay's trust-on-first-use certificate pin applies to (only that one).
//  - Direct mode's QR sign-in crypto (RSA-2048 keygen on a worker thread, OAEP decrypt).
//  - Secure random bytes from the OS.
//  - HTTP verbs QML's XMLHttpRequest refuses in Qt 4.7 (PATCH, DELETE), for discord.com.
//  - Photos: list the phone's pictures, and upload one shrunk to a small JPEG as
//    multipart/form-data (XHR can't send binary), to Discord or to the relay.
//  - Voice: upload a recording (VoiceRecorder) the same way, and download a voice
//    message to a file the phone's audio player can open.
//  - A system pop-up (Belle's discreet popup) for mentions while the app is in the
//    background: it shows over the home screen and other apps, which QML can't do.
//    Tapping it emits notificationTapped with the conversation it was about.
//  - Hide in the background / come back to the front, like Messaging: Back on the
//    home screen hides the app instead of closing it, so pings keep arriving.

#ifndef SYMBISCORD_NATIVE_H
#define SYMBISCORD_NATIVE_H

#include <QtCore/QByteArray>
#include <QtCore/QHash>
#include <QtCore/QList>
#include <QtCore/QMutex>
#include <QtCore/QObject>
#include <QtCore/QPair>
#include <QtCore/QPointer>
#include <QtCore/QSet>
#include <QtCore/QString>
#include <QtCore/QStringList>
#include <QtCore/QThread>
#include <QtCore/QVariant>

struct ra_key;
class QNetworkAccessManager;
class QUrl;
class QNetworkReply;
class GalleryThread;
class PhotoPrepThread;
class PopupObserver;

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
    Q_INVOKABLE void setRelayUploadTarget(const QString &url, const QString &key);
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

    // PATCH/DELETE to https://discord.com through the app's network manager (so the
    // browser headers apply). Returns an id for httpDone/httpAbort; 0 = refused.
    void setNetworkAccessManager(QNetworkAccessManager *nam) { m_nam = nam; }
    Q_INVOKABLE int httpCustom(const QString &method, const QString &url,
                               const QVariantMap &headers, const QString &body);
    Q_INVOKABLE void httpAbort(int id);

    // Newest pictures first (paths), at most `max`; answered by galleryReady.
    Q_INVOKABLE void galleryScan(int max);
    // POST `fields` + the picture at `path` (shrunk, re-encoded, as `fileField`
    // "photo.jpg") as multipart/form-data. Only to Discord's create-message endpoint
    // or the relay's /upload. Returns an id for httpDone / uploadProgress / httpAbort;
    // 0 = refused. A picture that can't be read ends with httpDone status 0 and a
    // {"error":"bad_photo","detail":...} body.
    Q_INVOKABLE int uploadPhoto(const QString &url, const QVariantMap &headers, const QVariantMap &fields,
                                const QString &fileField, const QString &path);

    // A recording made by VoiceRecorder (only files in its folder), as multipart: to
    // Discord's create-message endpoint (as an audio file) or the relay's /voice (which
    // makes it a real voice message). Answered like uploadPhoto.
    Q_INVOKABLE int uploadVoice(const QString &url, const QVariantMap &headers, const QVariantMap &fields,
                                const QString &fileField, const QString &path);
    // Save a voice message for playback: the relay's /voice (MP3) or, in direct mode, an
    // audio file on Discord's CDN. Answered by downloadDone(id, path) ("" = failed).
    Q_INVOKABLE int download(const QString &url, const QVariantMap &headers);
    Q_INVOKABLE QString voiceDir() const { return voiceFolder(); }
    static QString voiceFolder();           // where recordings and downloads live
    Q_INVOKABLE void clearVoiceCache();

    // Show a short system pop-up over whatever is on screen. Plain text only. Tapping
    // it emits notificationTapped(tag) (QML passes the channel id as the tag). Does
    // nothing off Symbian.
    Q_INVOKABLE void systemNotify(const QString &title, const QString &text, const QString &tag = QString());
    // Put Symbiscord behind other apps (it keeps running, like Messaging), or bring it
    // back to the front. Off Symbian: minimize / raise the window.
    Q_INVOKABLE void sendToBackground();
    Q_INVOKABLE void bringToForeground();
    void popupTapped(int commandId);  // from PopupObserver (Symbian)

signals:
    void downloadDone(int id, const QString &path);
    void raReady();
    void raFailed(const QString &reason);
    void httpDone(int id, int status, const QString &body, const QString &retryAfter);
    void galleryReady(const QStringList &paths);
    void uploadProgress(int id, int sent, int total);
    void notificationTapped(const QString &tag);

private slots:
    void keygenDone();
    void httpFinished();
    void galleryDone();
    void photoPrepared();
    void uploadProgressed(qint64 sent, qint64 total);
    void downloadFinished();
    void downloadProgressed(qint64 received, qint64 total);

private:
    QByteArray decrypt(const QString &b64, bool *ok);

    KeygenThread *m_thread;
    ra_key *m_key;
    QString m_spki;
    QString m_fingerprint;
    QNetworkAccessManager *m_nam;
    int m_nextHttp;
    QHash<int, QPointer<QNetworkReply> > m_http;

    struct Upload {
        Upload() : thread(0), aborted(false) {}
        QString url;
        QVariantMap headers;
        QVariantMap fields;
        QString fileField;
        PhotoPrepThread *thread;
        bool aborted;                   // cancelled; the thread is still running
    };
    QHash<int, Upload> m_uploads;       // photos being prepared (not yet sent)
    GalleryThread *m_gallery;
    int nextId();
    QString m_relayUploadUrl;
    QString m_relayUploadKey;
    QSet<int> m_relayUploads;           // preparing or posting
    static bool directUpload(const QUrl &url);
    bool uploadAllowed(const QString &url, const QVariantMap &headers, const char *relayPath = "/upload") const;
    void postMultipart(int id, const QString &url, const QVariantMap &headers, const QVariantMap &fields,
                       const QString &fileField, const QByteArray &filename, const QByteArray &mime,
                       const QByteArray &data);
    QHash<int, QPointer<QNetworkReply> > m_downloads;
    PopupObserver *m_popupObserver;     // Symbian only; 0 elsewhere
    int m_nextPopup;
    QHash<int, QString> m_popupTags;    // command id -> tag, the last few pop-ups only
};

#endif
