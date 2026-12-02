# Symbiscord: Qt 4.7.4/4.8 + Qt Quick 1.1 + Qt Quick Components for Symbian 1.1
# Build with Qt SDK 1.2.1 (Symbian Belle target) -> produces symbiscord.sis
TEMPLATE = app
TARGET = Symbiscord

QT += declarative network
CONFIG += qt-components
# QtMobility (feedback, multimedia) is only imported from QML at runtime and ships in
# Belle's ROM; no C++ uses it, so no MOBILITY build config is needed.

SOURCES += main.cpp
HEADERS += pinning.h
RESOURCES += symbiscord.qrc
OTHER_FILES += qml/*.qml qml/js/*.js

# `qmake CONFIG+=dev`: load QML from E:/F:/C:\Data\Symbiscord\qml if present (UI iteration).
dev: DEFINES += SYMBISCORD_DEV

symbian {
    # 0xE... = test/development UID range. Delight's InstallServer accepts unsigned .sis.
    TARGET.UID3 = 0xE0D15C0D
    TARGET.CAPABILITY += NetworkServices
    # Default heap is small; QML engine + decoded images need room.
    TARGET.EPOCHEAPSIZE = 0x40000 0x4000000
    TARGET.EPOCSTACKSIZE = 0x14000

    LIBS += -lavkon -leikcore -lcone

    ICON = symbiscord.svg

    vendorinfo = "%{\"Symbiscord\"}" ":\"Symbiscord\""
    my_deployment.pkg_prerules += vendorinfo
    DEPLOYMENT += my_deployment

    # Mention tone as a real file (SoundEffect cannot play from qrc on Symbian).
    tone.sources = qml/sounds/ping.wav
    tone.path = c:/data/Symbiscord/sounds
    DEPLOYMENT += tone

    DEPLOYMENT.display_name = Symbiscord
    VERSION = 1.0.0
}
