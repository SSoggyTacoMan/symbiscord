// Server list. A list (not an icon grid) on purpose: at 360 px wide, names and
// unread counts stay readable, and it scales to many servers without guessing icons.
import QtQuick 1.1
import com.nokia.symbian 1.1
import "js/theme.js" as T

Page {
    id: page
    property variant client
    property variant app
    objectName: "servers"
    orientationLock: PageOrientation.LockPortrait

    tools: ToolBarLayout {
        ToolButton { iconSource: "toolbar-back"; onClicked: Qt.quit() }
        ToolButton { iconSource: "toolbar-menu"; onClicked: menu.open() }
    }

    Menu {
        id: menu
        content: MenuLayout {
            MenuItem { text: "Reconnect"; onClicked: page.client.start() }
            MenuItem { text: "Relay settings"; onClicked: page.app.openSetup(false) }
            MenuItem { text: "Exit"; onClicked: Qt.quit() }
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
            anchors.verticalCenter: parent.verticalCenter
            text: "Servers"
            color: T.textStrong
            font.pixelSize: T.fontLarge
            font.bold: true
        }
        StatusPill {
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
        model: page.client ? page.client.guildModel : null
        cacheBuffer: 400

        delegate: Item {
            width: list.width
            height: 68
            Rectangle { anchors.fill: parent; color: ma.pressed ? T.bgPressed : "transparent" }
            Image {
                id: icon
                x: 16
                anchors.verticalCenter: parent.verticalCenter
                width: 48; height: 48
                sourceSize.width: 48; sourceSize.height: 48
                source: page.client ? page.client.mediaUrl(model.icon) : ""
                asynchronous: true
                smooth: false
                Rectangle { anchors.fill: parent; radius: 24; color: T.skeleton; visible: icon.status !== Image.Ready }
            }
            // Discord-style unread notch on the left edge.
            Rectangle {
                visible: hasUnread
                x: 0; width: 4; height: mentions > 0 ? 24 : 10; radius: 2
                anchors.verticalCenter: parent.verticalCenter
                color: T.textStrong
            }
            Text {
                textFormat: Text.PlainText  // remote strings: never auto-detect rich text
                anchors.left: icon.right; anchors.leftMargin: 14
                anchors.right: badge.left; anchors.rightMargin: 10
                anchors.verticalCenter: parent.verticalCenter
                text: name
                elide: Text.ElideRight
                color: hasUnread ? T.textStrong : T.text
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
            MouseArea { id: ma; anchors.fill: parent; onClicked: page.app.openGuild(gid) }
        }
    }

    ScrollDecorator { flickableItem: list }

    Skeleton {
        x: 16; y: header.height + 18
        width: parent.width - 32
        visible: page.client && !page.client.bootstrapped && page.client.connState !== "offline" && page.client.connState !== "auth"
    }

    // Relay unreachable / bad key on launch: say what to check, offer the fix.
    Column {
        visible: page.client && !page.client.bootstrapped && (page.client.connState === "offline" || page.client.connState === "auth")
        anchors.centerIn: parent
        width: parent.width - 48
        spacing: 16
        Text {
            textFormat: Text.PlainText  // remote strings: never auto-detect rich text
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            text: page.client && page.client.connState === "auth" ? "The relay rejected the key" : "Can't reach the relay"
            color: T.textStrong
            font.pixelSize: T.fontLarge
            font.bold: true
        }
        Text {
            textFormat: Text.PlainText  // remote strings: never auto-detect rich text
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            text: page.client ? (page.client.connState === "auth"
                    ? "Check RELAY_KEY in the relay's .env."
                    : page.client.relayUrl + "\nIs the relay running, and is the phone on the same WLAN? Retrying automatically.") : ""
            color: T.textDim
            font.pixelSize: T.fontSmall
        }
        Button { width: parent.width; text: "Retry now"; onClicked: page.client.start() }
        Button { width: parent.width; text: "Change relay"; onClicked: page.app.openSetup(false) }
    }

    Text {
        textFormat: Text.PlainText  // remote strings: never auto-detect rich text
        visible: page.client && page.client.bootstrapped && page.client.guildModel.count === 0
        anchors.centerIn: parent
        width: parent.width - 48
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        text: "The bot isn't in any servers yet.\nInvite it with the link from the relay README."
        color: T.textDim
        font.pixelSize: T.fontNormal
    }
}
