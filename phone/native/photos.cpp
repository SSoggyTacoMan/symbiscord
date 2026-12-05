#include "photos.h"

#include <QtCore/QBuffer>
#include <QtCore/QDateTime>
#include <QtCore/QDir>
#include <QtCore/QDirIterator>
#include <QtCore/QFileInfo>
#include <QtCore/QList>
#include <QtCore/QPair>
#include <QtGui/QImage>
#include <QtGui/QImageReader>
#include <QtGui/QPainter>

#include <algorithm>

static const int SCAN_ENTRIES_MAX = 4000;
static const int PNG_MAX_PIXELS = 2 * 1024 * 1024;  // Qt 4 may decode the entire PNG before scaling

QStringList pictureRoots()
{
    QStringList roots;
#ifdef Q_OS_SYMBIAN
    // N8: E: is the phone's mass memory, F: a memory card, C:\Data the phone memory.
    roots << QLatin1String("E:/Images") << QLatin1String("F:/Images") << QLatin1String("C:/Data/Images")
          << QLatin1String("E:/Pictures") << QLatin1String("F:/Pictures");
#else
    roots << QDir::homePath() + QLatin1String("/Pictures");
#endif
    return roots;
}

// Folders whose names start with "_" or "." hold thumbnails and caches (the Belle
// gallery's _PAlbTN), not photos.
static bool hiddenPath(const QString &path)
{
    return path.contains(QLatin1String("/_")) || path.contains(QLatin1String("/."));
}

static bool newerFirst(const QPair<qint64, QString> &a, const QPair<qint64, QString> &b)
{
    return a.first > b.first;
}

void GalleryThread::run()
{
    QList<QPair<qint64, QString> > all;
    QStringList roots;
    const QStringList candidates = pictureRoots();
    for (int r = 0; r < candidates.size(); ++r)
        if (QDir(candidates.at(r)).exists())
            roots.append(candidates.at(r));

    int remaining = SCAN_ENTRIES_MAX;
    for (int r = 0; r < roots.size(); ++r) {
        // Reserve a share for each remaining root; unused entries roll forward.
        int budget = remaining / (roots.size() - r);
        QStringList dirs;
        dirs.append(roots.at(r));
        for (int d = 0; d < dirs.size() && budget > 0; ++d) {
            QDirIterator it(dirs.at(d), QDir::AllEntries | QDir::Readable |
                            QDir::NoDotAndDotDot | QDir::NoSymLinks);
            while (budget > 0 && it.hasNext()) {
                const QString path = it.next();
                --budget;
                --remaining;
                if (hiddenPath(path))
                    continue;
                const QFileInfo fi = it.fileInfo();
                if (fi.isDir()) {
                    dirs.append(path);
                    continue;
                }
                const QString suffix = fi.suffix().toLower();
                if ((suffix == QLatin1String("jpg") || suffix == QLatin1String("jpeg") ||
                     suffix == QLatin1String("png")) && fi.size() > 0)
                    all.append(qMakePair((qint64)fi.lastModified().toTime_t(), path));
            }
        }
    }
    std::stable_sort(all.begin(), all.end(), newerFirst);
    for (int i = 0; i < all.size() && i < limit; ++i)
        found.append(all.at(i).second);
}

static QByteArray encodeJpeg(const QImage &img, int quality)
{
    QByteArray out;
    QBuffer buf(&out);
    buf.open(QIODevice::WriteOnly);
    if (!img.save(&buf, "JPEG", quality))
        return QByteArray();
    return out;
}

QByteArray preparePhoto(const QString &path, QString *error)
{
    QImageReader reader(path);
    const QByteArray format = reader.format().toLower();
    if (format != "jpeg" && format != "jpg" && format != "png") {
        *error = QLatin1String("That file isn't a JPEG or PNG picture.");
        return QByteArray();
    }
    QSize size = reader.size();
    if (!size.isValid() || size.width() < 1 || size.height() < 1) {
        *error = QLatin1String("Couldn't read that picture.");
        return QByteArray();
    }
    if (format == "png" && (qint64)size.width() * size.height() > PNG_MAX_PIXELS) {
        *error = QLatin1String("That PNG is too large to open. Choose a smaller picture or a JPEG.");
        return QByteArray();
    }
    if (size.width() > PHOTO_MAX_SIDE || size.height() > PHOTO_MAX_SIDE) {
        // The JPEG reader then decodes at 1/2, 1/4 or 1/8 scale (libjpeg's DCT scaling):
        // a 12 MP photo never has to fit in memory at full size.
        size.scale(PHOTO_MAX_SIDE, PHOTO_MAX_SIDE, Qt::KeepAspectRatio);
        reader.setScaledSize(size);
    }
    QImage img = reader.read();
    if (img.isNull()) {
        *error = QLatin1String("Couldn't read that picture.");
        return QByteArray();
    }
    if (img.hasAlphaChannel()) {
        // JPEG has no transparency: put a PNG on white rather than black.
        QImage flat(img.size(), QImage::Format_RGB32);
        flat.fill(0xffffffffu);
        QPainter p(&flat);
        p.drawImage(0, 0, img);
        p.end();
        img = flat;
    }
    static const int qualities[] = { 82, 70, 55 };
    for (int round = 0; round < 4; ++round) {
        for (int q = 0; q < 3; ++q) {
            const QByteArray jpeg = encodeJpeg(img, qualities[q]);
            if (jpeg.isEmpty()) {
                *error = QLatin1String("Couldn't make a JPEG of that picture.");
                return QByteArray();
            }
            if (jpeg.size() <= PHOTO_MAX_BYTES)
                return jpeg;
        }
        // Still too big (a very noisy picture): shrink and try again.
        img = img.scaled(img.width() * 3 / 4, img.height() * 3 / 4, Qt::KeepAspectRatio, Qt::SmoothTransformation);
    }
    *error = QLatin1String("That picture is too big to send.");
    return QByteArray();
}

void PhotoPrepThread::run()
{
    jpeg = preparePhoto(path, &error);
}
