// Symbiscord launcher: a thin native shell around the QML UI.
//
// Dev loop: if E:\Data\Symbiscord\qml\main.qml exists (copy the qml/ folder to the
// memory card over USB), it is loaded instead of the QML compiled into the .sis.
// So you build/install the .sis once and iterate on the UI by copying files.

#include <QtGui/QApplication>
#include <QtCore/QDir>
#include <QtCore/QFile>
#include <QtCore/QUrl>
#include <QtDeclarative/QDeclarativeEngine>
#include <QtDeclarative/QDeclarativeView>

#ifdef Q_OS_SYMBIAN
#include <eikenv.h>
#include <eikappui.h>
#include <aknenv.h>
#include <aknappui.h>
#endif

static QUrl pickSource()
{
    const char *overrides[] = {
        "E:/Data/Symbiscord/qml/main.qml",   // memory card ("Mass memory" on N8 is E:)
        "F:/Data/Symbiscord/qml/main.qml",   // microSD on N8
        "C:/Data/Symbiscord/qml/main.qml",
    };
    for (unsigned i = 0; i < sizeof(overrides) / sizeof(overrides[0]); ++i) {
        if (QFile::exists(QString::fromLatin1(overrides[i])))
            return QUrl::fromLocalFile(QString::fromLatin1(overrides[i]));
    }
    return QUrl(QLatin1String("qrc:/qml/main.qml"));
}

int main(int argc, char *argv[])
{
    QApplication app(argc, argv);
    app.setApplicationName(QLatin1String("Symbiscord"));

#ifdef Q_OS_SYMBIAN
    // Portrait lock at the native level too, so the status pane never rotates mid-chat.
    CAknAppUi *appUi = dynamic_cast<CAknAppUi *>(CEikonEnv::Static()->AppUi());
    if (appUi) {
        TRAP_IGNORE(appUi->SetOrientationL(CAknAppUi::EAppUiOrientationPortrait));
    }
#endif

    QDeclarativeView view;
    view.setResizeMode(QDeclarativeView::SizeRootObjectToView);
    // Opaque root: skip clearing/blending the background every frame.
    view.setAttribute(Qt::WA_OpaquePaintEvent);
    view.setAttribute(Qt::WA_NoSystemBackground);
    view.viewport()->setAttribute(Qt::WA_OpaquePaintEvent);
    view.viewport()->setAttribute(Qt::WA_NoSystemBackground);

    view.setSource(pickSource());
    view.showFullScreen();
    return app.exec();
}
