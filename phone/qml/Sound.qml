// Mention tone. Separate from Haptics.qml so either can fail to load alone.
import QtQuick 1.1
import QtMultimediaKit 1.1

Item {
    function ping() { tone.play() }
    // Symbian's MMF backend can't read qrc: resources, so the .sis also installs the
    // tone as a plain file. When the QML runs from the memory card (dev mode), the
    // relative path already points at a real file.
    SoundEffect {
        id: tone
        source: Qt.resolvedUrl("sounds/ping.wav").toString().indexOf("qrc:") === 0
                ? "file:///C:/Data/Symbiscord/sounds/ping.wav" : "sounds/ping.wav"
    }
}
