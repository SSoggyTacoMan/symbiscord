// Placeholder rows that gently pulse while content loads (instead of a frozen spinner).
import QtQuick 1.1
import "js/theme.js" as T

Column {
    id: sk
    property bool avatars: true
    property int rows: 7
    spacing: 18
    opacity: 0.6

    SequentialAnimation on opacity {
        running: sk.visible
        loops: Animation.Infinite
        NumberAnimation { to: 0.3; duration: 700; easing.type: Easing.InOutQuad }
        NumberAnimation { to: 0.7; duration: 700; easing.type: Easing.InOutQuad }
    }

    Repeater {
        model: sk.rows
        Item {
            width: sk.width
            height: T.avatar
            Rectangle {
                id: circle
                visible: sk.avatars
                width: T.avatar; height: T.avatar; radius: T.avatar / 2
                color: T.skeleton
            }
            Column {
                anchors.left: sk.avatars ? circle.right : parent.left
                anchors.leftMargin: sk.avatars ? 12 : 0
                spacing: 8
                Rectangle { width: 70 + (index * 37) % 60; height: 12; radius: 6; color: T.skeleton }
                Rectangle { width: sk.width - 90 - (index * 53) % 120; height: 12; radius: 6; color: T.skeleton }
            }
        }
    }
}
