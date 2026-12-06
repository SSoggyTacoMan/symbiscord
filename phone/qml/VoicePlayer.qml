// Voice message playback. Loaded through a Loader (like Sound.qml): if QtMultimediaKit
// is missing on a firmware, the app still runs and only playback is unavailable.
// Plays local files only: Native.download() saves them first (the relay's https and its
// pinned certificate are something the platform player can't do itself).
import QtQuick 1.1
import QtMultimediaKit 1.1

Item {
    property bool playing: audio.playing && !audio.paused
    property int position: audio.position
    property int duration: audio.duration
    signal ended()
    signal failed(string why)

    function play(url) {
        audio.stop();
        audio.source = url;
        audio.play();
    }
    function toggle() {
        if (!audio.playing) audio.play();
        else if (audio.paused) audio.play();
        else audio.pause();
    }
    function stop() {
        audio.stop();
        audio.source = "";
    }

    Audio {
        id: audio
        onStatusChanged: if (status === Audio.EndOfMedia) parent.ended()
        onError: parent.failed(errorString)
    }
}
