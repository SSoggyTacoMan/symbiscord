// Unread indicator: red pill with a count for mentions, a white dot for plain unread.
import QtQuick 1.1
import "js/theme.js" as T

Item {
    id: badge
    property int mentions: 0
    property bool unread: false

    width: mentions > 0 ? Math.max(24, label.paintedWidth + 14) : (unread ? 10 : 0)
    height: mentions > 0 ? 24 : 10
    visible: mentions > 0 || unread

    // A new ping makes the badge pop once.
    onMentionsChanged: if (mentions > 0) pop.restart()
    SequentialAnimation {
        id: pop
        NumberAnimation { target: badge; property: "scale"; to: 1.3; duration: 90 }
        NumberAnimation { target: badge; property: "scale"; to: 1.0; duration: 140; easing.type: Easing.OutBack }
    }

    Rectangle {
        anchors.fill: parent
        radius: height / 2
        color: mentions > 0 ? T.red : platformStyle.colorNormalLight
        smooth: true
    }
    Text {
        id: label
        anchors.centerIn: parent
        visible: mentions > 0
        text: mentions > 99 ? "99+" : mentions
        color: "white"
        font.pixelSize: T.fontTiny
        font.bold: true
    }
}
