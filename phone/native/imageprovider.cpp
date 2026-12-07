#include "imageprovider.h"

#include <QtCore/QBuffer>
#include <QtCore/QCryptographicHash>
#include <QtCore/QDir>
#include <QtCore/QEventLoop>
#include <QtCore/QFile>
#include <QtCore/QFileInfo>
#include <QtCore/QMutex>
#include <QtCore/QRegExp>
#include <QtCore/QStringList>
#include <QtCore/QThreadStorage>
#include <QtCore/QTimer>
#include <QtCore/QUrl>
#include <QtGui/QDesktopServices>
#include <QtGui/QImageIOHandler>
#include <QtGui/QImageReader>
#include <QtGui/QPainter>
#include <QtNetwork/QNetworkAccessManager>
#include <QtNetwork/QNetworkReply>
#include <QtNetwork/QNetworkRequest>

#include "native.h"
#include "qrcodegen.h"

static const int MIN_PX = 16, MAX_PX = 360;
static const qint64 MAX_FETCH = 8 * 1024 * 1024;
static const qint64 MAX_DECODE_BYTES = 16 * 1024 * 1024;  // combined raster budget
static const int CACHE_FILES = 600;
static const QRgb BG = qRgb(0, 0, 0);  // bgChat, like the relay's media.py

// Stops the event loop as soon as a reply grows past MAX_FETCH, so the phone never
// buffers a whole oversized CDN response just to reject it afterwards.
class FetchLoop : public QEventLoop
{
    Q_OBJECT
public:
    FetchLoop() : exceeded(false) {}
    bool exceeded;
public slots:
    void onProgress(qint64 received, qint64 total)
    {
        if (received > MAX_FETCH || total > MAX_FETCH) {
            exceeded = true;
            quit();
        }
    }
};

static QByteArray fromBase64Url(const QString &s)
{
    QByteArray b = s.toLatin1();
    b.replace('-', '+').replace('_', '/');
    while (b.size() % 4)
        b.append('=');
    return QByteArray::fromBase64(b);
}

// ---------------------------------------------------------------- disk cache

static void pruneCache(const QString &dir)
{
    QDir d(dir);
    const QFileInfoList files = d.entryInfoList(QStringList() << QLatin1String("*.jpg"),
                                               QDir::Files | QDir::NoSymLinks, QDir::Time);
    const QRegExp owned(QLatin1String("[0-9a-f]{40}\\.jpg"));
    int count = 0;
    for (int i = 0; i < files.size(); ++i) {
        if (!owned.exactMatch(files.at(i).fileName()))
            continue;  // not ours: never count or delete it
        ++count;       // newest first: keep the first CACHE_FILES
        if (count > CACHE_FILES)
            QFile::remove(files.at(i).absoluteFilePath());
    }
}

static QString cacheDir()
{
    static QString dir;
    static QMutex lock;
    QMutexLocker l(&lock);
    if (dir.isEmpty()) {
        dir = QDesktopServices::storageLocation(QDesktopServices::CacheLocation);
        if (dir.isEmpty())
            dir = QDir::tempPath() + QLatin1String("/symbiscord-cache");
        dir += QLatin1String("/img");
        QDir().mkpath(dir);
        pruneCache(dir);   // first use per run
    }
    return dir;
}

static QString cachePath(const QString &id)
{
    return cacheDir() + QLatin1Char('/') +
           QString::fromLatin1(QCryptographicHash::hash(id.toUtf8(), QCryptographicHash::Sha1).toHex()) +
           QLatin1String(".jpg");
}

// Save through the cache, pruning in batches so disk use stays bounded during a run.
static void cacheSave(const QString &path, const QImage &img, int quality)
{
    if (!img.save(path, "JPG", quality))
        return;
    static QMutex lock;
    static int writes = 0;
    QMutexLocker l(&lock);
    if (++writes % 32 == 0)
        pruneCache(QFileInfo(path).absolutePath());
}

// ---------------------------------------------------------------- fetching

static QThreadStorage<QNetworkAccessManager *> t_nam;

static QByteArray fetch(const QUrl &url)
{
    // Discord's CDN, plus Tenor's and Giphy's media hosts for GIF stills (the GIF picker),
    // plus one pinned Twemoji release's 72x72 PNGs for emoji the reaction bar doesn't bundle
    // (same rule as TWEMOJI_RE in relay/symrelay/media.py).
    const QString host = url.host().toLower();
    const bool gifHost = host == QLatin1String("media.tenor.com") || host == QLatin1String("media.giphy.com");
    const QRegExp twemoji(  // not static: QRegExp isn't safe to share between loader threads
        QLatin1String("^/gh/jdecked/twemoji@17\\.0\\.3/assets/72x72/[0-9a-f]{1,6}(-[0-9a-f]{1,6}){0,9}\\.png$"));
    const bool emojiPic = host == QLatin1String("cdn.jsdelivr.net") && url.port(443) == 443
                          && !url.hasQuery() && twemoji.exactMatch(url.path());
    if (url.scheme() != QLatin1String("https") || !(Native::isDiscordCdn(host) || gifHost || emojiPic))
        return QByteArray();  // never a general-purpose fetcher
    if (!t_nam.hasLocalData())
        t_nam.setLocalData(new QNetworkAccessManager);
    QNetworkRequest req(url);
    const QByteArray ua = Native::userAgent();
    if (!ua.isEmpty())
        req.setRawHeader("User-Agent", ua);
    QNetworkReply *reply = t_nam.localData()->get(req);
    FetchLoop loop;
    QTimer timer;
    timer.setSingleShot(true);
    QObject::connect(&timer, SIGNAL(timeout()), &loop, SLOT(quit()));
    QObject::connect(reply, SIGNAL(finished()), &loop, SLOT(quit()));
    QObject::connect(reply, SIGNAL(downloadProgress(qint64,qint64)),
                     &loop, SLOT(onProgress(qint64,qint64)));
    timer.start(20000);
    loop.exec();
    QByteArray data;
    if (loop.exceeded) {
        reply->abort();
    } else if (reply->isFinished() && reply->error() == QNetworkReply::NoError) {
        if (reply->bytesAvailable() <= MAX_FETCH)
            data = reply->readAll();
    } else {
        reply->abort();
    }
    reply->deleteLater();
    return data;
}

// ---------------------------------------------------------------- drawing

static QImage flatten(const QImage &src)
{
    QImage out(src.size(), QImage::Format_RGB32);
    out.fill(BG);
    QPainter p(&out);
    p.drawImage(0, 0, src);
    return out;
}

static QImage circle(const QImage &square, int px)
{
    // Supersample the edge: paint at 2x with antialiasing, then scale down smoothly.
    const int big = px * 2;
    QImage canvas(big, big, QImage::Format_RGB32);
    canvas.fill(BG);
    QPainter p(&canvas);
    p.setRenderHint(QPainter::Antialiasing, true);
    p.setRenderHint(QPainter::SmoothPixmapTransform, true);
    p.setPen(Qt::NoPen);
    p.setBrush(QBrush(square.scaled(big, big, Qt::IgnoreAspectRatio, Qt::SmoothTransformation)));
    p.drawEllipse(0, 0, big, big);
    p.end();
    return canvas.scaled(px, px, Qt::IgnoreAspectRatio, Qt::SmoothTransformation);
}

static QImage shrink(const QByteArray &data, int px, bool round)
{
    QBuffer buf;
    buf.setData(data);
    buf.open(QIODevice::ReadOnly);
    QImageReader reader(&buf);
    const QSize orig = reader.size();
    if (orig.isEmpty())
        return QImage();
    const qint64 pixels = (qint64)orig.width() * orig.height();
    QSize scaled;  // empty: decode at full size
    if (orig.width() > px * 2 || orig.height() > px * 2) {
        scaled = orig;
        scaled.scale(px * 2, px * 2, round ? Qt::KeepAspectRatioByExpanding : Qt::KeepAspectRatio);
        if (scaled.isEmpty())
            return QImage();
        if (!reader.supportsOption(QImageIOHandler::ScaledSize))
            scaled = QSize();
    }
    // Refuse what would not fit the app's heap rather than die trying: the most pixels
    // held at once, while decoding and right after.
    const QSize decoded = scaled.isEmpty() ? orig : scaled;
    const qint64 out = (qint64)decoded.width() * decoded.height();
    qint64 decoding;
    if (scaled.isEmpty()) {
        decoding = pixels;
    } else {
        const QByteArray format = reader.format().toLower();
        if (format == "jpeg" || format == "jpg") {
            // libjpeg decodes straight to a smaller size (1/2, 1/4 or 1/8): never the
            // full raster, so phone photos fit. Its output is under 2x the target per
            // side, but never smaller than 1/8 of the original; then Qt's final resize.
            const qint64 eighth = (qint64)((orig.width() + 7) / 8) * ((orig.height() + 7) / 8);
            decoding = qMax(4 * out, eighth) + out;
        } else {
            decoding = pixels + out;  // e.g. Qt 4.8's PNG handler: full size first, then scaled
        }
    }
    // Then the decoded image plus flatten()'s copy; for a circle, the centre square and
    // its flattened copy, cut first so a wide image never needs a full-width copy.
    const qint64 side = qMin(decoded.width(), decoded.height());
    const qint64 after = out + (round ? 2 * side * side : out);
    if (qMax(decoding, after) * 4 > MAX_DECODE_BYTES)
        return QImage();
    if (!scaled.isEmpty())
        reader.setScaledSize(scaled);
    QImage img = reader.read();  // first frame of a GIF
    if (img.isNull())
        return QImage();
    if (round) {
        const int s = qMin(img.width(), img.height());
        img = flatten(img.copy((img.width() - s) / 2, (img.height() - s) / 2, s, s));
        return circle(img, px);
    }
    img = flatten(img);
    return img.scaled(px, px, Qt::KeepAspectRatio, Qt::SmoothTransformation);
}

static QImage letterAvatar(const QString &name, int px)
{
    static const QRgb palette[] = {
        qRgb(88, 101, 242), qRgb(59, 165, 92), qRgb(250, 166, 26),
        qRgb(237, 66, 69), qRgb(235, 69, 158), qRgb(69, 168, 237)
    };
    const QString n = name.trimmed().isEmpty() ? QLatin1String("?") : name.trimmed();
    // Same colour pick as the relay: md5 of the name as a big integer, mod 6.
    const QByteArray md5 = QCryptographicHash::hash(n.toUtf8(), QCryptographicHash::Md5);
    int mod = 0;
    for (int i = 0; i < md5.size(); ++i)
        mod = (mod * 256 + (unsigned char)md5.at(i)) % 6;

    const int big = px * 2;
    QImage canvas(big, big, QImage::Format_RGB32);
    canvas.fill(BG);
    QPainter p(&canvas);
    p.setRenderHint(QPainter::Antialiasing, true);
    p.setRenderHint(QPainter::TextAntialiasing, true);
    p.setPen(Qt::NoPen);
    p.setBrush(QColor(palette[mod]));
    p.drawEllipse(0, 0, big, big);
    QFont f = p.font();
    f.setPixelSize(big * 45 / 100);
    f.setBold(true);
    p.setFont(f);
    p.setPen(Qt::white);
    p.drawText(QRect(0, 0, big, big), Qt::AlignCenter, n.left(1).toUpper());
    p.end();
    return canvas.scaled(px, px, Qt::IgnoreAspectRatio, Qt::SmoothTransformation);
}

static QImage qrImage(const QString &text, int maxPx)
{
    uint8_t qr[qrcodegen_BUFFER_LEN_MAX];
    uint8_t tmp[qrcodegen_BUFFER_LEN_MAX];
    const QByteArray utf8 = text.toUtf8();
    if (utf8.isEmpty() || !qrcodegen_encodeText(utf8.constData(), tmp, qr, qrcodegen_Ecc_MEDIUM,
                                                qrcodegen_VERSION_MIN, qrcodegen_VERSION_MAX,
                                                qrcodegen_Mask_AUTO, true))
        return QImage();
    const int modules = qrcodegen_getSize(qr);
    const int border = 4;   // the standard quiet zone
    const int scale = qMax(2, maxPx / (modules + 2 * border));
    const int side = (modules + 2 * border) * scale;
    QImage img(side, side, QImage::Format_RGB32);
    img.fill(qRgb(255, 255, 255));
    QPainter p(&img);
    for (int y = 0; y < modules; ++y)
        for (int x = 0; x < modules; ++x)
            if (qrcodegen_getModule(qr, x, y))
                p.fillRect((x + border) * scale, (y + border) * scale, scale, scale, Qt::black);
    return img;
}

// ---------------------------------------------------------------- provider

SymbiscordImageProvider::SymbiscordImageProvider()
    : QDeclarativeImageProvider(QDeclarativeImageProvider::Image)
{
}

QImage SymbiscordImageProvider::requestImage(const QString &id, QSize *size, const QSize &requestedSize)
{
    QImage out;
    const QStringList parts = id.split(QLatin1Char('/'));
    if (parts.size() >= 2 && parts.at(0) == QLatin1String("qr")) {
        out = qrImage(Native::qrText(), requestedSize.isValid() ? requestedSize.width() : 280);
    } else if (parts.size() >= 3) {
        const int px = qBound(MIN_PX, parts.at(1).toInt(), MAX_PX);
        const QString path = cachePath(id);
        if (QFile::exists(path))
            out.load(path);
        if (out.isNull()) {
            if (parts.at(0) == QLatin1String("l")) {
                out = letterAvatar(QString::fromUtf8(fromBase64Url(parts.at(2))), px);
            } else if (parts.at(0) == QLatin1String("m") && parts.size() >= 4) {
                const QUrl url = QUrl::fromEncoded(fromBase64Url(parts.at(3)));
                const QByteArray data = fetch(url);
                if (!data.isEmpty())
                    out = shrink(data, px, parts.at(2) == QLatin1String("c"));
            }
            if (!out.isNull())
                cacheSave(path, out, px <= 160 ? 70 : 80);
        }
    }
    if (size)
        *size = out.size();
    return out;
}

#include "imageprovider.moc"
