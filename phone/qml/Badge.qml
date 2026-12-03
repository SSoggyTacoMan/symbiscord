// Unread indicator: red pill with a count for mentions, a white dot for plain unread.
import QtQuick 1.1
import "js/theme.js" as T

Item {
    property int mentions: 0
    property bool unread: false

    width: mentions > 0 ? Math.max(24, label.paintedWidth + 14) : (unread ? 10 : 0)
    height: mentions > 0 ? 24 : 10
    visible: mentions > 0 || unread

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
