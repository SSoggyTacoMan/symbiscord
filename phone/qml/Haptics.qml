// Loaded through a Loader: if QtMobility feedback is missing on a firmware,
// the import fails here and the app simply runs without custom haptics.
import QtQuick 1.1
import QtMobility.feedback 1.1

Item {
    function tap() { tapFx.play() }
    function buzz() { buzzFx.start() }

    ThemeEffect { id: tapFx; effect: ThemeEffect.BasicButton }
    HapticsEffect {
        id: buzzFx
        attackIntensity: 0.0; attackTime: 40
        intensity: 1.0; duration: 140
        fadeTime: 60; fadeIntensity: 0.0
    }
}
