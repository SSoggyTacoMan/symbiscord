// image://symbiscord/... : direct mode's replacement for the relay's /media and /avatar.
//
//   m/<px>/<c|s>/<base64url of a Discord CDN URL>   fetched, scaled to px; c = round
//   l/<px>/<base64url of a name>                     letter avatar (round)
//   qr/<serial>                                      the current sign-in QR (Native::qrText)
//
// Same look as the relay: opaque images, round ones with the black chat background baked
// into the corners (no clipping or alpha blending needed in QML 1.1). Results are cached
// on disk. Fetching blocks, so QML Images using it must set `asynchronous: true` (Qt then
// calls the provider on a loader thread).

#ifndef SYMBISCORD_IMAGEPROVIDER_H
#define SYMBISCORD_IMAGEPROVIDER_H

#include <QtDeclarative/QDeclarativeImageProvider>

class SymbiscordImageProvider : public QDeclarativeImageProvider
{
public:
    SymbiscordImageProvider();
    QImage requestImage(const QString &id, QSize *size, const QSize &requestedSize);
};

#endif
