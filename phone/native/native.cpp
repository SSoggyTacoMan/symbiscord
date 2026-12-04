#include "native.h"

#include <QtCore/QBuffer>
#include <QtCore/QFile>
#include <QtCore/QUrl>
#include <QtNetwork/QNetworkAccessManager>
#include <QtNetwork/QNetworkReply>
#include <QtNetwork/QNetworkRequest>

#include "racrypto.h"

#ifdef Q_OS_SYMBIAN
#include <e32base.h>
#include <random.h>
#endif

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
    : QObject(parent), m_thread(0), m_key(0), m_nam(0), m_nextHttp(0)
{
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
    if (++m_nextHttp <= 0)
        m_nextHttp = 1;
    const int id = m_nextHttp;
    reply->setProperty("symbiscordHttpId", id);
    m_http.insert(id, reply);
    connect(reply, SIGNAL(finished()), this, SLOT(httpFinished()));
    return id;
}

void Native::httpAbort(int id)
{
    QPointer<QNetworkReply> reply = m_http.take(id);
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
    const QVariant code = reply->attribute(QNetworkRequest::HttpStatusCodeAttribute);
    const int status = code.isValid() ? code.toInt() : 0;
    const QByteArray raw = reply->read(HTTP_BODY_MAX);
    const QByteArray after = reply->rawHeader("Retry-After");
    const QString text = QString::fromUtf8(raw.constData(), raw.size());
    const QString retry = QString::fromLatin1(after.constData(), after.size());
    emit httpDone(id, status, text, retry);
}
