// The phone's active profile (General, Silent, Meeting, ...), so the mention tone
// follows it like the built-in Messaging app. Loaded through a Loader: if QtMobility
// systeminfo is missing on a firmware, the import fails here and the tone plays as before.
import QtQuick 1.1
import QtMobility.systeminfo 1.1

Item {
    // Read on every ping: the property asks the system each time, so the profile can
    // change while the app runs without any change monitoring. An unknown value (or an
    // enum this firmware lacks) plays the tone: a missed ping is worse than a loud one.
    function toneAllowed() {
        var p = info.currentProfile;
        return p !== DeviceInfo.SilentProfile && p !== DeviceInfo.VibProfile;
    }
    DeviceInfo { id: info }
}
