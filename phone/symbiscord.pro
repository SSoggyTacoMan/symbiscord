# Symbiscord: Qt 4.7.4/4.8 + Qt Quick 1.1 + Qt Quick Components for Symbian 1.1
# Build with Qt SDK 1.2.1 (Symbian Belle target) -> produces symbiscord.sis
TEMPLATE = app
TARGET = Symbiscord

QT += declarative network
CONFIG += qt-components
# QtMobility ships in Belle's ROM. QML imports feedback and multimedia at runtime; C++
# uses multimedia for recording voice messages (native/voicerecorder.cpp).
CONFIG += mobility
MOBILITY += multimedia

SOURCES += main.cpp
HEADERS += pinning.h

# Direct mode (docs/DIRECT-MODE.md): WebSocket gateway client, image provider, QR sign-in.
SOURCES += native/directsocket.cpp native/native.cpp native/imageprovider.cpp native/photos.cpp native/pairserver.cpp native/voicerecorder.cpp
HEADERS += native/directsocket.h native/native.h native/imageprovider.h native/photos.h native/pairserver.h native/voicerecorder.h
SOURCES += native/wire.c native/racrypto.c 3rdparty/qrcodegen/qrcodegen.c
HEADERS += native/wire.h native/racrypto.h 3rdparty/qrcodegen/qrcodegen.h
INCLUDEPATH += native 3rdparty/qrcodegen 3rdparty/mbedtls/include 3rdparty/mbedtls/library
# mbedTLS subset for RSA-OAEP/SHA-256 (config: native/mbedtls_symbiscord_config.h)
SOURCES += 3rdparty/mbedtls/library/aes.c 3rdparty/mbedtls/library/asn1parse.c \
           3rdparty/mbedtls/library/asn1write.c 3rdparty/mbedtls/library/bignum.c \
           3rdparty/mbedtls/library/bignum_core.c 3rdparty/mbedtls/library/constant_time.c \
           3rdparty/mbedtls/library/ctr_drbg.c 3rdparty/mbedtls/library/md.c \
           3rdparty/mbedtls/library/oid.c 3rdparty/mbedtls/library/platform_util.c \
           3rdparty/mbedtls/library/rsa.c 3rdparty/mbedtls/library/rsa_alt_helpers.c \
           3rdparty/mbedtls/library/sha256.c
RESOURCES += symbiscord.qrc
OTHER_FILES += qml/*.qml qml/js/*.js

# `qmake CONFIG+=dev`: load QML from E:/F:/C:\Data\Symbiscord\qml if present (UI iteration).
dev: DEFINES += SYMBISCORD_DEV

symbian {
    # 0xE... = test/development UID range. Delight's InstallServer accepts unsigned .sis.
    TARGET.UID3 = 0xE0D15C0D
    # UserEnvironment: the microphone, for voice messages.
    TARGET.CAPABILITY += NetworkServices UserEnvironment
    # Default heap is small; QML engine + decoded images need room.
    TARGET.EPOCHEAPSIZE = 0x40000 0x4000000
    TARGET.EPOCSTACKSIZE = 0x14000

    # apgrfx + ws32: TApaTask (hide in the background / bring to the front, like Messaging).
    LIBS += -lavkon -leikcore -lcone -lapgrfx -lws32
    # libz: zlib-stream gateway compression. random: TRandom::SecureRandomL.
    LIBS += -llibz -lrandom
    # mbedTLS and the QR encoder are C99 (stdbool, declarations in for loops).
    # GCCE passes OPTION flags to C++ too; g++ only warns about -std=gnu99 there.
    MMP_RULES += "OPTION GCCE -std=gnu99"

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
