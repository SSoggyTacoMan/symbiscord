// Pinned messages of the open channel, newest pin first, drawn like the chat itself.
// Long-press a pin to copy its text.
import QtQuick 1.1
import com.nokia.symbian 1.1
import "js/theme.js" as T

Page {
    id: page
    property variant client
    property variant app
    objectName: "pins"
    orientationLock: PageOrientation.LockPortrait

    tools: ToolBarLayout {
        ToolButton { iconSource: "toolbar-back"; onClicked: pageStack.pop() }
        ToolButton {
            iconSource: "toolbar-refresh"
            enabled: page.client && !page.client.pinsLoading
            onClicked: page.client.loadPins(page.client.pinsChannel)
        }
    }

    Rectangle { anchors.fill: parent; color: T.bgChat }

    PageHeader {
        id: header
        title: "Pinned in " + (page.client ? page.client.currentChannelPrefix + page.client.currentChannelName : "")
        client: page.client
    }

    ListView {
        id: list
        anchors.top: header.bottom
        anchors.bottom: parent.bottom
        width: parent.width
        clip: true
        model: page.client ? page.client.pinModel : null
        cacheBuffer: 600
        delegate: MessageDelegate {
            client: page.client
            onLongPressed: if (body !== "") page.app.copy(body)
        }
    }
    ScrollDecorator { flickableItem: list }

    BusyIndicator {
        anchors.centerIn: parent
        visible: page.client && page.client.pinsLoading && list.count === 0
        running: visible
    }

    Column {
        anchors.centerIn: parent
        width: parent.width - 48
        spacing: 16
        visible: page.client && !page.client.pinsLoading && list.count === 0
        Text {
            textFormat: Text.PlainText
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            text: page.client && page.client.pinsFailed ? "Couldn't load the pinned messages."
                                                       : "Nothing is pinned here yet."
            color: platformStyle.colorNormalMid
            font.pixelSize: T.fontNormal
        }
        Button {
            width: parent.width
            visible: page.client && page.client.pinsFailed
            text: "Try again"
            onClicked: page.client.loadPins(page.client.pinsChannel)
        }
    }
}
