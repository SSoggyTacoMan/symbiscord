// Channels of one server, grouped by category, with unread state and mention counts.
import QtQuick 1.1
import com.nokia.symbian 1.1
import "js/theme.js" as T

Page {
    id: page
    property variant client
    property variant app
    objectName: "channels"
    orientationLock: PageOrientation.LockPortrait

    tools: ToolBarLayout {
        ToolButton { iconSource: "toolbar-back"; onClicked: pageStack.pop() }
        ToolButton { iconSource: "toolbar-menu"; onClicked: menu.open() }
    }

    Menu {
        id: menu
        content: MenuLayout {
            MenuItem { text: "Reconnect"; onClicked: page.client.start() }
            MenuItem { text: "Relay settings"; onClicked: page.app.openSetup(false) }
        }
    }

    Rectangle { anchors.fill: parent; color: T.bgList }

    Rectangle {
        id: header
        width: parent.width
        height: T.touch
        color: T.bgChrome
        z: 2
        Text {
            textFormat: Text.PlainText  // remote strings: never auto-detect rich text
            anchors.left: parent.left; anchors.leftMargin: 16
            anchors.right: pill.left; anchors.rightMargin: 8
            anchors.verticalCenter: parent.verticalCenter
            text: page.client ? page.client.currentGuildName : ""
            elide: Text.ElideRight
            color: T.textStrong
            font.pixelSize: T.fontLarge
            font.bold: true
        }
        StatusPill {
            id: pill
            client: page.client
            anchors.right: parent.right; anchors.rightMargin: 12
            anchors.verticalCenter: parent.verticalCenter
        }
    }

    ListView {
        id: list
        anchors.top: header.bottom
        anchors.bottom: parent.bottom
        width: parent.width
        clip: true
        model: page.client ? page.client.channelModel : null
        cacheBuffer: 400

        section.property: "category"
        section.delegate: Item {
            width: list.width
            height: section !== "" ? 40 : 8
            Text {
                textFormat: Text.PlainText  // remote strings: never auto-detect rich text
                visible: section !== ""
                x: 16
                anchors.bottom: parent.bottom; anchors.bottomMargin: 6
                text: section.toUpperCase()
                color: T.textDim
                font.pixelSize: T.fontTiny
                font.bold: true
            }
        }

        delegate: Item {
            width: list.width
            height: T.touch
            Rectangle { anchors.fill: parent; color: ma.pressed ? T.bgPressed : "transparent" }
            Rectangle {
                visible: hasUnread
                x: 0; width: 4; height: 10; radius: 2
                anchors.verticalCenter: parent.verticalCenter
                color: T.textStrong
            }
            Text {
                textFormat: Text.PlainText  // remote strings: never auto-detect rich text
                id: hash
                x: 16
                anchors.verticalCenter: parent.verticalCenter
                text: "#"
                color: T.textFaint
                font.pixelSize: T.fontLarge
            }
            Text {
                textFormat: Text.PlainText  // remote strings: never auto-detect rich text
                anchors.left: hash.right; anchors.leftMargin: 8
                anchors.right: badge.left; anchors.rightMargin: 10
                anchors.verticalCenter: parent.verticalCenter
                text: name
                elide: Text.ElideRight
                color: hasUnread ? T.textStrong : T.textDim
                font.pixelSize: T.fontNormal
                font.bold: hasUnread
            }
            Badge {
                id: badge
                anchors.right: parent.right; anchors.rightMargin: 16
                anchors.verticalCenter: parent.verticalCenter
                mentions: model.mentions
                unread: false
            }
            MouseArea { id: ma; anchors.fill: parent; onClicked: page.app.openChat(cid) }
        }
    }

    ScrollDecorator { flickableItem: list }

    Text {
        textFormat: Text.PlainText  // remote strings: never auto-detect rich text
        visible: page.client && page.client.bootstrapped && page.client.channelModel.count === 0
        anchors.centerIn: parent
        width: parent.width - 48
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        text: "No channels the bot can read here.\nCheck its View Channel permission."
        color: T.textDim
        font.pixelSize: T.fontNormal
    }
}
