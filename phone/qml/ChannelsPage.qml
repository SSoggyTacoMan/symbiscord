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
            MenuItem {
                text: page.client && page.client.muteRev >= 0 && page.client.isMuted(page.client.currentGuild)
                      ? "Unmute this server" : "Mute this server"
                onClicked: page.app.toggleMute(page.client.currentGuild)
            }
            MenuItem { text: "Reconnect"; onClicked: page.client.start() }
            MenuItem { text: "Connection settings"; onClicked: page.app.openSetup(false) }
            MenuItem { text: "Sign out of Discord"; onClicked: page.app.confirmSignOut() }
        }
    }

    Rectangle { anchors.fill: parent; color: T.bgChat }

    PageHeader {
        id: header
        title: page.client ? page.client.currentGuildName : ""
        client: page.client
    }

    ListView {
        id: list
        anchors.top: header.bottom
        anchors.bottom: parent.bottom
        width: parent.width
        clip: true
        model: page.client ? page.client.channelModel : null
        cacheBuffer: 400

        // Categories as native Belle list headings (right-aligned, themed strip).
        section.property: "category"
        section.delegate: Item {
            width: list.width
            height: section !== "" ? heading.height : 0
            ListHeading {
                id: heading
                visible: section !== ""
                ListItemText {
                    textFormat: Text.PlainText  // remote strings: never auto-detect rich text
                    anchors.fill: parent.paddingItem
                    role: "Heading"
                    text: section
                }
            }
        }

        delegate: ListItem {
            id: item
            // Muted here, or the whole server is: dim, no unread dot (mentions still count).
            property bool muted: page.client && page.client.muteRev >= 0 && page.client.channelMuted(cid)
            onClicked: page.app.openChat(cid)
            onPressAndHold: page.app.muteMenuFor(cid)

            ListItemText {
                id: hash
                role: "Title"
                anchors.left: item.paddingItem.left
                anchors.verticalCenter: parent.verticalCenter
                text: model.prefix
                color: item.mode === "pressed" ? platformStyle.colorPressed : platformStyle.colorNormalDark
            }
            ListItemText {
                textFormat: Text.PlainText  // remote strings: never auto-detect rich text
                role: "Title"
                anchors.left: hash.right; anchors.leftMargin: platformStyle.paddingSmall
                anchors.right: badge.left; anchors.rightMargin: platformStyle.paddingMedium
                anchors.verticalCenter: parent.verticalCenter
                text: name
                elide: Text.ElideRight
                // No `mode` passed: ListItemText would overwrite this binding on press.
                color: item.mode === "pressed" ? platformStyle.colorPressed
                     : item.muted ? platformStyle.colorNormalDark
                     : hasUnread ? platformStyle.colorNormalLight : platformStyle.colorNormalMid
            }
            Badge {
                id: badge
                anchors.right: item.paddingItem.right
                anchors.verticalCenter: parent.verticalCenter
                mentions: model.mentions
                unread: model.hasUnread && model.mentions === 0 && !item.muted
            }
        }
    }

    // Belle's fast-scroll: drag the right edge to jump between categories.
    SectionScroller { listView: list }

    ScrollDecorator { flickableItem: list }

    Skeleton {
        x: platformStyle.paddingLarge; y: header.height + 18
        width: parent.width - 2 * platformStyle.paddingLarge
        avatars: false
        visible: page.client && !page.client.bootstrapped
                 && page.client.connState !== "offline" && page.client.connState !== "auth"
    }

    Text {
        textFormat: Text.PlainText  // remote strings: never auto-detect rich text
        visible: page.client && page.client.bootstrapped && page.client.channelModel.count === 0
        anchors.centerIn: parent
        width: parent.width - 48
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        text: "No channels you can read here."
        color: platformStyle.colorNormalMid
        font.pixelSize: T.fontNormal
    }
}
