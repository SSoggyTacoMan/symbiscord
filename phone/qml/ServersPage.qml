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
            MenuItem { text: "Connection settings"; onClicked: page.app.openSetup(false) }
            MenuItem { text: "Sign out of Discord"; onClicked: page.app.confirmSignOut() }
            MenuItem { text: "Exit"; onClicked: Qt.quit() }
        }
    }

    Rectangle { anchors.fill: parent; color: T.bgChat }

    PageHeader { id: header; title: "Servers"; client: page.client }

    ListView {
        id: list
        anchors.top: header.bottom
        anchors.bottom: parent.bottom
        width: parent.width
        clip: true
        model: page.client ? page.client.guildModel : null
        cacheBuffer: 400

        // Native Belle row: themed press highlight, separator, drill-down arrow.
        delegate: ListItem {
            id: item
            height: Math.max(implicitHeight, 64)
            subItemIndicator: true
            onClicked: page.app.openGuild(gid)

            Image {
                id: icon
                anchors.left: item.paddingItem.left
                anchors.verticalCenter: parent.verticalCenter
                width: 48; height: 48
                sourceSize.width: 48; sourceSize.height: 48
                source: page.client ? page.client.mediaUrl(model.icon) : ""
                asynchronous: true
                smooth: false
                Rectangle { anchors.fill: parent; radius: 24; color: T.skeleton; visible: icon.status !== Image.Ready }
            }
            ListItemText {
                textFormat: Text.PlainText  // remote strings: never auto-detect rich text
                role: "Title"
                anchors.left: icon.right; anchors.leftMargin: platformStyle.paddingLarge
                anchors.right: badge.left; anchors.rightMargin: platformStyle.paddingMedium
                anchors.verticalCenter: parent.verticalCenter
                text: name
                elide: Text.ElideRight
                // Unread servers in the full light colour, read ones a step back.
                // No `mode` passed: ListItemText would overwrite this binding on press.
                color: item.mode === "pressed" ? platformStyle.colorPressed
                     : hasUnread ? platformStyle.colorNormalLight : platformStyle.colorNormalMid
            }
            Badge {
                id: badge
                // Leave room for the drill-down arrow ListItem draws on the right.
                anchors.right: item.paddingItem.right; anchors.rightMargin: platformStyle.graphicSizeSmall + platformStyle.paddingMedium
                anchors.verticalCenter: parent.verticalCenter
                mentions: model.mentions
                unread: model.hasUnread && model.mentions === 0
            }
        }
    }

    ScrollDecorator { flickableItem: list }

    Skeleton {
        x: platformStyle.paddingLarge; y: header.height + 18
        width: parent.width - 2 * platformStyle.paddingLarge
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
            text: page.client && page.client.connState === "auth" ? "The relay rejected the key"
                : page.client && page.client.directBroken ? "Direct mode didn't start"
                : page.client && page.client.direct ? "Can't reach Discord" : "Can't reach the relay"
            color: platformStyle.colorNormalLight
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
                    : page.client.directBroken ? "This build's in-app relay failed to load. Use relay mode in Connection settings."
                    : page.client.direct ? "Check the connection. Retrying automatically."
                    : page.client.relayUrl + "\nIs the relay running? Retrying automatically.") : ""
            color: platformStyle.colorNormalMid
            font.pixelSize: T.fontSmall
        }
        Button { width: parent.width; visible: !(page.client && page.client.directBroken); text: "Retry now"; onClicked: page.client.start() }
        Button { width: parent.width; text: "Connection settings"; onClicked: page.app.openSetup(false) }
    }

    Text {
        textFormat: Text.PlainText  // remote strings: never auto-detect rich text
        visible: page.client && page.client.bootstrapped && page.client.ready
                 && page.client.guildModel.count === 0
        anchors.centerIn: parent
        width: parent.width - 48
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        text: "No servers or DMs yet."
        color: platformStyle.colorNormalMid
        font.pixelSize: T.fontNormal
    }

    Text {
        textFormat: Text.PlainText
        visible: page.client && page.client.bootstrapped && page.client.stopped !== ""
                 && page.client.guildModel.count === 0
        anchors.centerIn: parent
        width: parent.width - 48
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        text: "Connection stopped.\nA Discord message was too large for this phone."
        color: platformStyle.colorNormalMid
        font.pixelSize: T.fontNormal
    }

    Text {
        textFormat: Text.PlainText
        visible: page.client && page.client.bootstrapped && !page.client.ready
                 && page.client.stopped === "" && page.client.guildModel.count === 0
        anchors.centerIn: parent
        width: parent.width - 48
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        text: page.client && page.client.connState === "online" ? "Loading your servers…"
                                                               : "Waiting for the connection…"
        color: platformStyle.colorNormalMid
        font.pixelSize: T.fontNormal
    }
}
