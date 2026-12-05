// Network manager for all QML networking (XMLHttpRequest and Image), installed through
// QDeclarativeEngine::setNetworkAccessManagerFactory().
//
// 1. Certificate pinning for the RELAY ONLY (trust on first use). The relay uses a
//    self-signed certificate: the first time the app talks to the configured relay
//    host:port over HTTPS it remembers that certificate's SHA-1 fingerprint, and from
//    then on accepts ONLY that certificate there. A different certificate (someone
//    intercepting) makes every request fail instead of leaking the relay key.
//    Every other host (discord.com in direct mode) gets normal CA validation and no
//    exceptions: a certificate error there is a failed request, never a new pin.
//
// 2. Direct mode: requests to discord.com get the browser-style headers QML's
//    XMLHttpRequest isn't allowed to set (User-Agent, Origin, Referer, Sec-*), from
//    Native::setDiscordHeaders().

#ifndef SYMBISCORD_PINNING_H
#define SYMBISCORD_PINNING_H

#include <QtCore/QCryptographicHash>
#include <QtCore/QSettings>
#include <QtDeclarative/QDeclarativeNetworkAccessManagerFactory>
#include <QtNetwork/QNetworkAccessManager>
#include <QtNetwork/QNetworkReply>
#include <QtNetwork/QNetworkRequest>
#include <QtNetwork/QSslCertificate>
#include <QtNetwork/QSslConfiguration>
#include <QtNetwork/QSslError>

#include "native/native.h"

class PinningNetworkAccessManager : public QNetworkAccessManager
{
    Q_OBJECT
public:
    explicit PinningNetworkAccessManager(QObject *parent = 0)
        : QNetworkAccessManager(parent)
    {
        connect(this, SIGNAL(sslErrors(QNetworkReply*, QList<QSslError>)),
                this, SLOT(checkPin(QNetworkReply*, QList<QSslError>)));
    }

protected:
    QNetworkReply *createRequest(Operation op, const QNetworkRequest &original, QIODevice *data)
    {
        if (!Native::isDiscordHost(original.url().host()))
            return QNetworkAccessManager::createRequest(op, original, data);
        QNetworkRequest req(original);
        const QList<QPair<QByteArray, QByteArray> > headers = Native::discordHeaders();
        for (int i = 0; i < headers.size(); ++i) {
            if (!req.hasRawHeader(headers.at(i).first))
                req.setRawHeader(headers.at(i).first, headers.at(i).second);
        }
        return QNetworkAccessManager::createRequest(op, req, data);
    }

private slots:
    void checkPin(QNetworkReply *reply, const QList<QSslError> &)
    {
        const QUrl url = reply->url();
        if (!Native::isRelayHost(url.host(), url.port(443)))
            return;  // not the relay: leave the errors in place, the request fails
        const QSslCertificate cert = reply->sslConfiguration().peerCertificate();
        if (cert.isNull())
            return;
        // Qt 4's QCryptographicHash has no SHA-256; SHA-1 is fine here because an
        // attacker would need a second preimage of this exact certificate.
        const QString fingerprint = QString::fromLatin1(
            QCryptographicHash::hash(cert.toDer(), QCryptographicHash::Sha1).toHex());
        const QString key = QLatin1String("pins/") + url.host() + QLatin1Char('_')
                            + QString::number(url.port(443));

        QSettings settings;  // lives in the app's private directory on Symbian
        const QString pinned = settings.value(key).toString();
        if (pinned.isEmpty()) {
            settings.setValue(key, fingerprint);  // first use: remember it
            reply->ignoreSslErrors();
        } else if (pinned == fingerprint) {
            reply->ignoreSslErrors();
        }
        // else: mismatch. Do nothing, so Qt aborts the request.
    }
};

class PinningNetworkAccessManagerFactory : public QDeclarativeNetworkAccessManagerFactory
{
public:
    QNetworkAccessManager *create(QObject *parent)
    {
        return new PinningNetworkAccessManager(parent);
    }
};

#endif
