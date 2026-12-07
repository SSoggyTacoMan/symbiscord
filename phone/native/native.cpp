#include "native.h"

#include <QtCore/QBuffer>
#include <QtCore/QCryptographicHash>
#include <QtCore/QDateTime>
#include <QtCore/QDir>
#include <QtCore/QFile>
#include <QtCore/QFileInfo>
#include <QtCore/QRegExp>
#include <QtCore/QUrl>
#include <QtNetwork/QNetworkAccessManager>
#include <QtNetwork/QNetworkReply>
#include <QtNetwork/QNetworkRequest>

#include "photos.h"
#include "racrypto.h"

#ifdef Q_OS_SYMBIAN
#include <e32base.h>
#include <random.h>
#include <akndiscreetpopup.h>   // avkon: system pop-ups (Symbian^3 and later)
#include <aknsconstants.h>      // KAknsIIDNone
#include <eikcmobs.h>           // MEikCommandObserver: told when a pop-up is tapped
#include <eikenv.h>
#include <apgtask.h>            // TApaTask: send to background / bring to front
#endif
#include <QtGui/QApplication>
#include <QtGui/QWidget>

// Shared with the network threads (image provider): guarded by g_lock.
static QMutex g_lock;
static QList<QPair<QByteArray, QByteArray> > g_headers;
static QByteArray g_userAgent;
static QString g_relayHost;
static int g_relayPort = -1;
static QString g_qrText;

// ---------------------------------------------------------------- randomness

static int osEntropy(void *, unsigned char *buf, size_t len)
{
#ifdef Q_OS_SYMBIAN
    TPtr8 ptr(buf, (TInt)len, (TInt)len);  // SecureRandomL fills up to the current length
    TRAPD(err, TRandom::SecureRandomL(ptr));
    // KErrNotSecure: the generator hasn't gathered enough entropy since boot. Refuse
    // rather than make a guessable key or WebSocket mask.
    return err == KErrNone ? 0 : -1;
#else
    QFile f(QLatin1String("/dev/urandom"));
    if (!f.open(QIODevice::ReadOnly))
        return -1;
    return f.read((char *)buf, (qint64)len) == (qint64)len ? 0 : -1;
#endif
}

bool Native::secureRandomBytes(int n, QByteArray *out)
{
    if (n < 0)
        return false;
    QByteArray bytes(n, '\0');
    if (osEntropy(0, (unsigned char *)bytes.data(), (size_t)n) != 0)
        return false;  // never guess: callers must fail the operation instead
    *out = bytes;
    return true;
}

// ---------------------------------------------------------------- headers / hosts

Native::Native(QObject *parent)
    : QObject(parent), m_thread(0), m_key(0), m_nam(0), m_nextHttp(0), m_gallery(0),
      m_popupObserver(0), m_nextPopup(0)
{
}

// A worker still running at exit: wait briefly (photo work is short), then let the
// OS end it with the process rather than destroy a running QThread.
static void retireThread(QThread *t)
{
    if (!t)
        return;
    t->disconnect();
    if (!t->wait(5000)) {
        t->setParent(0);
        return;
    }
    delete t;
}

Native::~Native()
{
    if (m_thread) {
        // Still generating at exit: don't block quitting for up to a minute. Detach it;
        // the OS ends the thread with the process.
        m_thread->disconnect(this);
        m_thread->setParent(0);
        m_thread = 0;
    }
    retireThread(m_gallery);
    m_gallery = 0;
    QHash<int, Upload>::iterator it;
    for (it = m_uploads.begin(); it != m_uploads.end(); ++it)
        retireThread(it.value().thread);
    m_uploads.clear();
    raForget();
}

void Native::setDiscordHeaders(const QVariantMap &headers)
{
    QMutexLocker lock(&g_lock);
    g_headers.clear();
    g_userAgent.clear();
    for (QVariantMap::const_iterator it = headers.constBegin(); it != headers.constEnd(); ++it) {
        const QByteArray name = it.key().toLatin1();
        const QByteArray value = it.value().toString().toUtf8();
        if (name.toLower() == "user-agent")
            g_userAgent = value;
        g_headers.append(qMakePair(name, value));
    }
}

QByteArray Native::userAgent()
{
    QMutexLocker lock(&g_lock);
    return g_userAgent;
}

QList<QPair<QByteArray, QByteArray> > Native::discordHeaders()
{
    QMutexLocker lock(&g_lock);
    return g_headers;
}

bool Native::isDiscordHost(const QString &host)
{
    const QString h = host.toLower();
    return h == QLatin1String("discord.com") || h.endsWith(QLatin1String(".discord.com"));
}

bool Native::isDiscordCdn(const QString &host)
{
    const QString h = host.toLower();
    return h == QLatin1String("cdn.discordapp.com") || h == QLatin1String("media.discordapp.net")
           || h.endsWith(QLatin1String(".discordapp.net"));
}

void Native::setRelayUrl(const QString &url)
{
    QMutexLocker lock(&g_lock);
    const QUrl u(url);
    g_relayHost = url.isEmpty() ? QString() : u.host().toLower();
    g_relayPort = u.port(443);
}

void Native::setRelayUploadTarget(const QString &url, const QString &key)
{
    if (url == m_relayUploadUrl && key == m_relayUploadKey)
        return;
    m_relayUploadUrl = url;
    m_relayUploadKey = key;
    const QSet<int> cancelled = m_relayUploads;
    foreach (int id, cancelled) {
        httpAbort(id);
        emit httpDone(id, 0, QString(), QString());
    }
}

bool Native::isRelayHost(const QString &host, int port)
{
    QMutexLocker lock(&g_lock);
    return !g_relayHost.isEmpty() && host.toLower() == g_relayHost && port == g_relayPort;
}

QString Native::randomHex(int bytes)
{
    QByteArray b;
    if (!secureRandomBytes(qBound(1, bytes, 64), &b))
        return QString();  // entropy not ready; the caller gets an empty id
    return QString::fromLatin1(b.toHex());
}

void Native::setQrText(const QString &text)
{
    QMutexLocker lock(&g_lock);
    g_qrText = text;
}

QString Native::qrText()
{
    QMutexLocker lock(&g_lock);
    return g_qrText;
}

// ---------------------------------------------------------------- QR sign-in crypto

void KeygenThread::run()
{
    key = ra_keygen(osEntropy, 0);
}

void Native::raPrepare()
{
    if (m_key) {
        emit raReady();
        return;
    }
    if (m_thread)
        return;  // already generating
    m_thread = new KeygenThread(this);
    connect(m_thread, SIGNAL(finished()), this, SLOT(keygenDone()));
    m_thread->start(QThread::LowPriority);
}

static QString base64Url(const QByteArray &data)
{
    QByteArray b = data.toBase64();
    b.replace('+', '-').replace('/', '_');
    while (b.endsWith('='))
        b.chop(1);
    return QString::fromLatin1(b);
}

void Native::keygenDone()
{
    KeygenThread *t = m_thread;
    m_thread = 0;
    ra_key *key = t->key;
    t->key = 0;
    t->deleteLater();
    if (!key) {
        emit raFailed(QLatin1String("Couldn't make a sign-in key (the phone's random generator isn't ready yet?)"));
        return;
    }
    unsigned char der[300];
    const size_t n = ra_spki_der(key, der, sizeof(der));
    if (n == 0) {
        ra_free(key);
        emit raFailed(QLatin1String("Couldn't export the sign-in key"));
        return;
    }
    unsigned char hash[32];
    ra_sha256(der, n, hash);
    m_key = key;
    m_spki = QString::fromLatin1(QByteArray((const char *)der, (int)n).toBase64());
    m_fingerprint = base64Url(QByteArray((const char *)hash, 32));
    emit raReady();
}

QByteArray Native::decrypt(const QString &b64, bool *ok)
{
    *ok = false;
    if (!m_key)
        return QByteArray();
    const QByteArray in = QByteArray::fromBase64(b64.toLatin1());
    unsigned char out[256];
    const int n = ra_decrypt(m_key, (const unsigned char *)in.constData(), (size_t)in.size(),
                             out, sizeof(out));
    if (n < 0)
        return QByteArray();
    *ok = true;
    return QByteArray((const char *)out, n);
}

QString Native::raDecryptBase64Url(const QString &b64)
{
    bool ok;
    const QByteArray plain = decrypt(b64, &ok);
    return ok ? base64Url(plain) : QString();
}

QString Native::raDecryptText(const QString &b64)
{
    bool ok;
    const QByteArray plain = decrypt(b64, &ok);
    return ok ? QString::fromUtf8(plain) : QString();
}

void Native::raForget()
{
    if (m_key) {
        ra_free(m_key);
        m_key = 0;
    }
    m_spki.clear();
    m_fingerprint.clear();
    setQrText(QString());
}

// ---------------------------------------------------------------- PATCH / DELETE

static const qint64 HTTP_BODY_MAX = 1024 * 1024;  // Discord's answers here are small

int Native::nextId()
{
    if (++m_nextHttp <= 0)
        m_nextHttp = 1;
    return m_nextHttp;
}

int Native::httpCustom(const QString &method, const QString &url,
                       const QVariantMap &headers, const QString &body)
{
    const QUrl u(url);
    const QByteArray verb = method.toUpper().toLatin1();
    // Only what QML can't do itself, and only to Discord: this is not a general proxy.
    if (!m_nam || (verb != "PATCH" && verb != "DELETE") || u.scheme() != QLatin1String("https")
        || !isDiscordHost(u.host()) || !u.userInfo().isEmpty() || (u.port() != -1 && u.port() != 443))
        return 0;
    QNetworkRequest req(u);
    for (QVariantMap::const_iterator it = headers.constBegin(); it != headers.constEnd(); ++it)
        req.setRawHeader(it.key().toLatin1(), it.value().toString().toUtf8());
    QBuffer *data = 0;
    if (!body.isEmpty()) {
        data = new QBuffer;
        data->setData(body.toUtf8());
        data->open(QIODevice::ReadOnly);
    }
    QNetworkReply *reply = m_nam->sendCustomRequest(req, verb, data);
    if (data)
        data->setParent(reply);  // lives exactly as long as the request
    const int id = nextId();
    reply->setProperty("symbiscordHttpId", id);
    m_http.insert(id, reply);
    connect(reply, SIGNAL(finished()), this, SLOT(httpFinished()));
    return id;
}

void Native::httpAbort(int id)
{
    m_relayUploads.remove(id);
    if (m_uploads.contains(id)) {
        // Still being prepared: keep the entry (the destructor must still wait for its
        // thread) and let photoPrepared() drop the result.
        m_uploads[id].aborted = true;
        return;
    }
    QPointer<QNetworkReply> reply = m_http.take(id);
    if (!reply)
        reply = m_downloads.take(id);
    if (reply) {
        reply->disconnect(this);
        reply->abort();
        reply->deleteLater();
    }
}

void Native::httpFinished()
{
    QNetworkReply *reply = qobject_cast<QNetworkReply *>(sender());
    if (!reply)
        return;
    const int id = reply->property("symbiscordHttpId").toInt();
    reply->deleteLater();
    if (!m_http.contains(id))
        return;  // aborted
    m_http.remove(id);
    m_relayUploads.remove(id);
    const QVariant code = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute);
    const int status = code.isValid() ? code.toInt() : 0;
    const QByteArray raw = reply->read(HTTP_BODY_MAX);
    const QByteArray after = reply->rawHeader("Retry-After");
    const QString text = QString::fromUtf8(raw.constData(), raw.size());
    const QString retry = QString::fromLatin1(after.constData(), after.size());
    emit httpDone(id, status, text, retry);
}

// ---------------------------------------------------------------- photos

void Native::galleryScan(int max)
{
    if (m_gallery)
        return;  // one scan at a time; its galleryReady answers every caller
    m_gallery = new GalleryThread(qBound(1, max, 1000), this);
    connect(m_gallery, SIGNAL(finished()), this, SLOT(galleryDone()));
    m_gallery->start(QThread::LowPriority);
}

void Native::galleryDone()
{
    GalleryThread *t = m_gallery;
    m_gallery = 0;
    if (!t)
        return;
    const QStringList found = t->found;
    t->deleteLater();
    emit galleryReady(found);
}

// Discord's create-message endpoint, or the relay's /upload: nothing else gets a file.
bool Native::directUpload(const QUrl &u)
{
    return isDiscordHost(u.host()) && u.port(443) == 443 &&
           QRegExp(QLatin1String("/api/v\\d+/channels/\\d{1,20}/messages")).exactMatch(u.path());
}

bool Native::uploadAllowed(const QString &url, const QVariantMap &headers, const char *relayPath) const
{
    const QUrl u(url);
    if (u.scheme() != QLatin1String("https") || !u.userInfo().isEmpty() || u.hasQuery() || u.hasFragment())
        return false;
    return directUpload(u) ||
           (!m_relayUploadUrl.isEmpty() && url == m_relayUploadUrl + QLatin1String(relayPath) &&
            headers.contains(QLatin1String("X-Relay-Key")) &&
            headers.value(QLatin1String("X-Relay-Key")).toString() == m_relayUploadKey);
}

int Native::uploadPhoto(const QString &url, const QVariantMap &headers, const QVariantMap &fields,
                        const QString &fileField, const QString &path)
{
    if (!m_nam || !uploadAllowed(url, headers))
        return 0;
    // Field names go into part headers: keep them to plain names like "files[0]".
    const QRegExp name(QLatin1String("[A-Za-z0-9_\\[\\]]{1,32}"));
    if (!name.exactMatch(fileField))
        return 0;
    for (QVariantMap::const_iterator it = fields.constBegin(); it != fields.constEnd(); ++it)
        if (!name.exactMatch(it.key()))
            return 0;
    Upload up;
    up.url = url;
    up.headers = headers;
    up.fields = fields;
    up.fileField = fileField;
    up.thread = new PhotoPrepThread(path, this);
    const int id = nextId();
    up.thread->setProperty("symbiscordHttpId", id);
    m_uploads.insert(id, up);
    if (!directUpload(QUrl(url))) m_relayUploads.insert(id);
    connect(up.thread, SIGNAL(finished()), this, SLOT(photoPrepared()));
    up.thread->start(QThread::LowPriority);
    return id;
}

static QByteArray part(const QByteArray &boundary, const QString &name, const QByteArray &extraHeaders,
                       const QByteArray &data)
{
    QByteArray out("--");
    out += boundary;
    out += "\r\nContent-Disposition: form-data; name=\"";
    out += name.toLatin1();
    out += "\"";
    out += extraHeaders;
    out += "\r\n\r\n";
    out += data;
    out += "\r\n";
    return out;
}

void Native::photoPrepared()
{
    PhotoPrepThread *t = qobject_cast<PhotoPrepThread *>(sender());
    if (!t)
        return;
    const int id = t->property("symbiscordHttpId").toInt();
    const QByteArray jpeg = t->jpeg;
    const QString error = t->error;
    t->deleteLater();
    if (!m_uploads.contains(id))
        return;
    const Upload up = m_uploads.take(id);
    if (up.aborted)
        return;  // cancelled while preparing
    if (!uploadAllowed(up.url, up.headers)) {
        m_relayUploads.remove(id);
        emit httpDone(id, 0, QString(), QString());
        return;
    }
    if (jpeg.isEmpty()) {
        m_relayUploads.remove(id);
        QString detail = error;
        detail.replace(QLatin1Char('"'), QLatin1Char('\''));
        emit httpDone(id, 0, QLatin1String("{\"error\":\"bad_photo\",\"detail\":\"") + detail + QLatin1String("\"}"),
                      QString());
        return;
    }
    postMultipart(id, up.url, up.headers, up.fields, up.fileField, "photo.jpg", "image/jpeg", jpeg);
}

void Native::postMultipart(int id, const QString &url, const QVariantMap &headers, const QVariantMap &fields,
                           const QString &fileField, const QByteArray &filename, const QByteArray &mime,
                           const QByteArray &data)
{
    QByteArray rnd;
    if (!secureRandomBytes(12, &rnd))
        rnd = QByteArray::number(QDateTime::currentDateTime().toTime_t()) + QByteArray::number(id);
    const QByteArray boundary = "symbiscord-" + rnd.toHex();

    QByteArray body;
    for (QVariantMap::const_iterator it = fields.constBegin(); it != fields.constEnd(); ++it) {
        const QByteArray type = it.key() == QLatin1String("payload_json")
                                ? QByteArray("\r\nContent-Type: application/json") : QByteArray();
        body += part(boundary, it.key(), type, it.value().toString().toUtf8());
    }
    body += part(boundary, fileField, "; filename=\"" + filename + "\"\r\nContent-Type: " + mime, data);
    body += "--" + boundary + "--\r\n";

    QNetworkRequest req((QUrl(url)));
    for (QVariantMap::const_iterator it = headers.constBegin(); it != headers.constEnd(); ++it) {
        const QByteArray key = it.key().toLatin1();
        if (key.toLower() == "content-type" || key.toLower() == "content-length")
            continue;
        req.setRawHeader(key, it.value().toString().toUtf8());
    }
    req.setHeader(QNetworkRequest::ContentTypeHeader, QByteArray("multipart/form-data; boundary=") + boundary);
    QNetworkReply *reply = m_nam->post(req, body);
    reply->setProperty("symbiscordHttpId", id);
    m_http.insert(id, reply);
    connect(reply, SIGNAL(uploadProgress(qint64, qint64)), this, SLOT(uploadProgressed(qint64, qint64)));
    connect(reply, SIGNAL(finished()), this, SLOT(httpFinished()));
}

void Native::uploadProgressed(qint64 sent, qint64 total)
{
    QNetworkReply *reply = qobject_cast<QNetworkReply *>(sender());
    if (!reply)
        return;
    const int id = reply->property("symbiscordHttpId").toInt();
    if (m_http.contains(id) && total > 0)
        emit uploadProgress(id, (int)sent, (int)total);
}

// ---------------------------------------------------------------- voice

static const qint64 VOICE_MAX = 3 * 1024 * 1024;

QString Native::voiceFolder()
{
#ifdef Q_OS_SYMBIAN
    // A public folder on purpose: the audio player (MMF) runs in another process and
    // can't read the app's private folder. Other apps can read it too, so it is emptied
    // on every launch (main.cpp) and on sign-out (clearVoiceCache()); the outbox that
    // might still need a recording lives in memory only, so nothing is lost.
    const QString dir = QLatin1String("C:/Data/Symbiscord/voice");
#else
    const QString dir = QDir::tempPath() + QLatin1String("/symbiscord-voice");
#endif
    QDir().mkpath(dir);
    return dir;
}

void Native::clearVoiceCache()
{
    QDir d(voiceDir());
    const QStringList files = d.entryList(QDir::Files);
    foreach (const QString &f, files)
        d.remove(f);
}

static QByteArray audioMime(const QString &suffix)
{
    const QString s = suffix.toLower();
    if (s == QLatin1String("m4a") || s == QLatin1String("mp4")) return "audio/mp4";
    if (s == QLatin1String("aac")) return "audio/aac";
    if (s == QLatin1String("amr")) return "audio/amr";
    if (s == QLatin1String("wav")) return "audio/wav";
    if (s == QLatin1String("mp3")) return "audio/mpeg";
    return QByteArray();
}

int Native::uploadVoice(const QString &url, const QVariantMap &headers, const QVariantMap &fields,
                        const QString &fileField, const QString &path)
{
    if (!m_nam || !uploadAllowed(url, headers, "/voice"))
        return 0;
    const QRegExp name(QLatin1String("[A-Za-z0-9_\\[\\]]{1,32}"));
    if (!name.exactMatch(fileField))
        return 0;
    for (QVariantMap::const_iterator it = fields.constBegin(); it != fields.constEnd(); ++it)
        if (!name.exactMatch(it.key()))
            return 0;
    // Only our own recordings: never an arbitrary file the page names.
    const QFileInfo info(path);
    const QByteArray mime = audioMime(info.suffix());
    if (mime.isEmpty() || info.canonicalPath() != QFileInfo(voiceDir()).canonicalFilePath()
        || !info.fileName().startsWith(QLatin1String("rec-")) || info.size() <= 0 || info.size() > VOICE_MAX)
        return 0;
    QFile f(info.canonicalFilePath());
    if (!f.open(QIODevice::ReadOnly))
        return 0;
    const QByteArray data = f.readAll();
    const int id = nextId();
    if (!directUpload(QUrl(url))) m_relayUploads.insert(id);
    postMultipart(id, url, headers, fields, fileField,
                  "voice-message." + info.suffix().toLower().toLatin1(), mime, data);
    return id;
}

int Native::download(const QString &url, const QVariantMap &headers)
{
    if (!m_nam)
        return 0;
    const QUrl u(url);
    if (u.scheme() != QLatin1String("https") || !u.userInfo().isEmpty())
        return 0;
    QString suffix;
    const bool relay = !m_relayUploadUrl.isEmpty() && url.startsWith(m_relayUploadUrl + QLatin1String("/voice?"))
                       && headers.value(QLatin1String("X-Relay-Key")).toString() == m_relayUploadKey;
    if (relay) {
        suffix = QLatin1String("mp3");
    } else if (isDiscordCdn(u.host()) && u.port(443) == 443) {
        suffix = QFileInfo(u.path()).suffix().toLower();
        if (audioMime(suffix).isEmpty())
            return 0;                      // OGG/Opus: the phone can't play it
    } else {
        return 0;
    }
    const QString file = voiceDir() + QLatin1Char('/')
        + QString::fromLatin1(QCryptographicHash::hash(url.toUtf8(), QCryptographicHash::Sha1).toHex())
        + QLatin1Char('.') + suffix;
    const int id = nextId();
    if (QFile::exists(file)) {
        QMetaObject::invokeMethod(this, "downloadDone", Qt::QueuedConnection, Q_ARG(int, id), Q_ARG(QString, file));
        return id;
    }
    QNetworkRequest req(u);
    if (relay)
        req.setRawHeader("X-Relay-Key", m_relayUploadKey.toUtf8());
    QNetworkReply *reply = m_nam->get(req);
    reply->setProperty("symbiscordHttpId", id);
    reply->setProperty("symbiscordFile", file);
    m_downloads.insert(id, reply);
    connect(reply, SIGNAL(downloadProgress(qint64, qint64)), this, SLOT(downloadProgressed(qint64, qint64)));
    connect(reply, SIGNAL(finished()), this, SLOT(downloadFinished()));
    return id;
}

// Stop an oversized download while it streams, instead of buffering it all first.
// Both the bytes so far and the declared Content-Length count.
void Native::downloadProgressed(qint64 received, qint64 total)
{
    QNetworkReply *reply = qobject_cast<QNetworkReply *>(sender());
    if (reply && (received > VOICE_MAX * 2 || total > VOICE_MAX * 2))
        reply->abort();                    // finished() follows with an error: downloadDone(id, "")
}

void Native::downloadFinished()
{
    QNetworkReply *reply = qobject_cast<QNetworkReply *>(sender());
    if (!reply)
        return;
    reply->deleteLater();
    const int id = reply->property("symbiscordHttpId").toInt();
    if (!m_downloads.contains(id))
        return;
    m_downloads.remove(id);
    const QString file = reply->property("symbiscordFile").toString();
    const QVariant code = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute);
    const QByteArray data = reply->read(VOICE_MAX * 2 + 1);
    if (reply->error() != QNetworkReply::NoError || !code.isValid() || code.toInt() != 200
        || data.isEmpty() || data.size() > VOICE_MAX * 2) {
        emit downloadDone(id, QString());
        return;
    }
    QFile f(file + QLatin1String(".part"));
    if (!f.open(QIODevice::WriteOnly) || f.write(data) != data.size()) {
        f.remove();
        emit downloadDone(id, QString());
        return;
    }
    f.close();
    QFile::remove(file);
    if (!QFile::rename(file + QLatin1String(".part"), file)) {
        emit downloadDone(id, QString());
        return;
    }
    emit downloadDone(id, file);
}

// ---------------------------------------------------------------- system pop-up

// Remote text (names, message snippets): one line, short, no control characters.
static QString popupLine(const QString &s, int max)
{
    QString out = s.simplified();
    for (int i = 0; i < out.size(); ++i) {
        if (out.at(i).category() == QChar::Other_Control || out.at(i).category() == QChar::Other_Format)
            out[i] = QLatin1Char(' ');
    }
    if (out.size() > max) {
        int cut = max - 1;
        if (cut > 0 && out.at(cut - 1).isHighSurrogate())
            --cut;                         // don't split an emoji's surrogate pair
        out = out.left(cut) + QChar(0x2026);
    }
    return out;
}

static const int POPUP_CMD_BASE = 0x5C0D0000;

#ifdef Q_OS_SYMBIAN
// The system calls ProcessCommandL(commandId) when the user taps a pop-up we showed.
// It runs inside an Avkon active object: hand it to Qt's event loop and return, so
// nothing in QML can leave (throw) through Symbian code.
class PopupObserver : public MEikCommandObserver
{
public:
    explicit PopupObserver(Native *n) : m_native(n) {}
    void ProcessCommandL(TInt aCommandId) { m_native->popupTapped(aCommandId); }
private:
    Native *m_native;
};
#else
class PopupObserver {};
#endif

void Native::popupTapped(int commandId)
{
    // Only ids we handed out. Avkon reserves its own command ids (such as the
    // close command, EAknDiscreetPopupCmdClose); those, and stale ids, must not
    // bring the app forward.
    if (!m_popupTags.contains(commandId))
        return;
    const QString tag = m_popupTags.take(commandId);  // one tap per pop-up
    // Queued: we're called from inside Symbian's active scheduler.
    QMetaObject::invokeMethod(this, "notificationTapped", Qt::QueuedConnection, Q_ARG(QString, tag));
}

void Native::systemNotify(const QString &title, const QString &text, const QString &tag)
{
#ifdef Q_OS_SYMBIAN
    const QString t = popupLine(title, 40);
    const QString b = popupLine(text, 100);
    TPtrC tDes(reinterpret_cast<const TUint16 *>(t.utf16()), t.length());
    TPtrC bDes(reinterpret_cast<const TUint16 *>(b.utf16()), b.length());
    if (!m_popupObserver)
        m_popupObserver = new PopupObserver(this);  // never deleted: a pop-up still on screen holds it
    // Our command ids live in their own range, far from 0 ("no command") and from
    // Avkon's reserved ids. Keep only the last few tags, so a long day of pings
    // doesn't grow the table.
    const int n = m_nextPopup++;
    const int cmd = POPUP_CMD_BASE + (n & 0xFFFF);
    m_popupTags.remove(POPUP_CMD_BASE + ((n - 8) & 0xFFFF));
    m_popupTags.insert(cmd, tag.left(32));
    // A *global* popup is drawn by the system, so it shows while Symbiscord is in the
    // background. Tapping it calls our observer, which brings the app forward on that
    // conversation (QML: app.openFromPopup). The app UID (TARGET.UID3 in
    // symbiscord.pro) is a second way for the system to bring us forward.
    const TUid app = TUid::Uid(0xE0D15C0D);
    TRAP_IGNORE(CAknDiscreetPopup::ShowGlobalPopupL(tDes, bDes, KAknsIIDNone, KNullDesC,
                                                    0, 0, 0, cmd, m_popupObserver, app, KNullUid));
#else
    Q_UNUSED(title);
    Q_UNUSED(text);
    Q_UNUSED(tag);
#endif
}

// ---------------------------------------------------------------- background / front

void Native::sendToBackground()
{
#ifdef Q_OS_SYMBIAN
    // What the task switcher does: our window group goes behind the others. The app
    // keeps running, so the long-poll (and the pop-ups) carry on.
    CEikonEnv *env = CEikonEnv::Static();
    if (!env)
        return;
    TApaTask task(env->WsSession());
    task.SetWgId(env->RootWin().Identifier());
    task.SendToBackground();
#else
    if (QWidget *w = QApplication::activeWindow())
        w->showMinimized();
#endif
}

void Native::bringToForeground()
{
#ifdef Q_OS_SYMBIAN
    CEikonEnv *env = CEikonEnv::Static();
    if (!env)
        return;
    TApaTask task(env->WsSession());
    task.SetWgId(env->RootWin().Identifier());
    task.BringToForeground();
#else
    QWidgetList all = QApplication::topLevelWidgets();
    for (int i = 0; i < all.size(); ++i) {
        if (all.at(i)->isVisible() || all.at(i)->isMinimized()) {
            all.at(i)->showNormal();
            all.at(i)->raise();
            all.at(i)->activateWindow();
        }
    }
#endif
}
