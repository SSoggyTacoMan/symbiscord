// Small connection pill. Invisible while everything is fine; never a dialog.
import QtQuick 1.1
import "js/theme.js" as T

Rectangle {
    id: pill
    property variant client
    property string mode: !client ? "online"
                          : !client.signedIn ? "online"
                          : client.connState === "online" && !client.ready && client.stopped !== "" ? "stopped"
                          : client.connState === "online" && !client.ready ? "discord"
                          : client.connState
    property string label: mode === "connecting" ? (client && client.everOnline ? "Reconnecting…" : "Connecting…")
                         : mode === "offline" ? "Offline"
                         : mode === "auth" ? "Bad relay key"
                         : mode === "discord" ? "Discord reconnecting…"
                         : mode === "stopped" ? "Stopped · tap to retry"
                         : ""

    width: label === "" ? 0 : txt.paintedWidth + 28
    height: 26
    radius: 13
    smooth: true
    color: mode === "offline" || mode === "auth" || mode === "stopped" ? T.red : T.orange
    opacity: label === "" ? 0 : 1
    visible: opacity > 0
    Behavior on opacity { NumberAnimation { duration: 200 } }

    Rectangle {
        id: dot
        width: 8; height: 8; radius: 4
        color: "white"
        anchors.left: parent.left; anchors.leftMargin: 9
        anchors.verticalCenter: parent.verticalCenter
        SequentialAnimation on opacity {
            running: pill.visible && pill.mode !== "offline" && pill.mode !== "auth" && pill.mode !== "stopped"
            loops: Animation.Infinite
            NumberAnimation { to: 0.2; duration: 500 }
            NumberAnimation { to: 1.0; duration: 500 }
        }
    }
    // Direct mode stops retrying after a message too big for the phone (each retry
    // would be a fresh IDENTIFY); a tap asks for the server list, which tries once more.
    MouseArea {
        anchors.fill: parent
        anchors.margins: -10       // the pill is small; give the finger some room
        enabled: pill.mode === "stopped"
        onClicked: pill.client.bootstrap(null)
    }
    Text {
        id: txt
        text: pill.label
        anchors.left: dot.right; anchors.leftMargin: 5
        anchors.verticalCenter: parent.verticalCenter
        color: "white"
        font.pixelSize: T.fontTiny
        font.bold: true
    }
}
