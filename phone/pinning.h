// Certificate pinning for the relay connection (trust on first use).
//
// The N8's root certificate store is from ~2011, so a normal CA-signed chain can't be
// validated. Instead: the first time the app talks to a relay host:port over HTTPS it
// remembers that certificate's SHA-1 fingerprint, and from then on accepts ONLY that
// certificate for that host:port. A different certificate (e.g. someone intercepting
// the connection) makes every request fail instead of leaking the relay key.
//
// Installed for all QML networking (XMLHttpRequest and Image) through
// QDeclarativeEngine::setNetworkAccessManagerFactory().

#ifndef SYMBISCORD_PINNING_H
#define SYMBISCORD_PINNING_H

#include <QtCore/QCryptographicHash>
#include <QtCore/QSettings>
#include <QtDeclarative/QDeclarativeNetworkAccessManagerFactory>
#include <QtNetwork/QNetworkAccessManager>
#include <QtNetwork/QNetworkReply>
#include <QtNetwork/QSslCertificate>
#include <QtNetwork/QSslConfiguration>
#include <QtNetwork/QSslError>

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

private slots:
    void checkPin(QNetworkReply *reply, const QList<QSslError> &)
    {
        const QSslCertificate cert = reply->sslConfiguration().peerCertificate();
        if (cert.isNull())
            return;  // leave the errors in place: request fails
        // Qt 4's QCryptographicHash has no SHA-256; SHA-1 is fine here because an
        // attacker would need a second preimage of this exact certificate.
        const QString fingerprint = QString::fromLatin1(
            QCryptographicHash::hash(cert.toDer(), QCryptographicHash::Sha1).toHex());
        const QString key = QLatin1String("pins/") + reply->url().host() + QLatin1Char('_')
                            + QString::number(reply->url().port(443));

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
