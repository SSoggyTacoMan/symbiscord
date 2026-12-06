// Pick a GIF to send: Discord's own GIF search (Tenor), trending until you search.
// The grid shows stills (cheap); tapping one sends its link, which Discord turns into
// the GIF for everyone, exactly like the official apps. Hold one to preview it moving.
import QtQuick 1.1
import com.nokia.symbian 1.1
import "js/theme.js" as T

Page {
    id: page
    property variant client
    property variant app
    objectName: "gifs"
    orientationLock: PageOrientation.LockPortrait

    property string previewSrc: ""

    signal picked(string url)

    tools: ToolBarLayout {
        ToolButton { iconSource: "toolbar-back"; onClicked: pageStack.pop() }
    }

    Component.onCompleted: if (client) client.loadGifs("")

    Rectangle { anchors.fill: parent; color: T.bgChat }

    PageHeader { id: header; title: "Send a GIF"; client: page.client }

    Item {
        id: searchBar
        anchors.top: header.bottom
        width: parent.width
        height: T.touch + 16
        TextField {
            id: search
            x: 8; y: 8
            width: parent.width - 16
            height: T.touch
            placeholderText: "Search Tenor"
            inputMethodHints: Qt.ImhNoPredictiveText
            Keys.onReturnPressed: { typingPause.stop(); page.client.loadGifs(search.text); grid.forceActiveFocus(); }
            Keys.onEnterPressed: { typingPause.stop(); page.client.loadGifs(search.text); grid.forceActiveFocus(); }
            // Search as you pause typing, not on every key: each search is a Discord request.
            onTextChanged: typingPause.restart()
        }
        Timer {
            id: typingPause
            interval: 700
            onTriggered: page.client.loadGifs(search.text)
        }
    }

    GridView {
        id: grid
        anchors.top: searchBar.bottom
        anchors.bottom: parent.bottom
        width: parent.width
        clip: true
        cellWidth: Math.floor(width / 3)
        cellHeight: cellWidth
        cacheBuffer: cellHeight * 2
        model: page.client ? page.client.gifModel : null

        delegate: Item {
            width: grid.cellWidth
            height: grid.cellHeight
            Image {
                id: still
                anchors.fill: parent
                anchors.margins: 2
                sourceSize.width: 112
                fillMode: Image.PreserveAspectCrop
                clip: true
                asynchronous: true
                smooth: false
                source: preview !== "" && page.client ? page.client.mediaUrl(preview) : ""
                Rectangle { anchors.fill: parent; color: T.skeleton; visible: still.status !== Image.Ready }
            }
            Rectangle { anchors.fill: parent; anchors.margins: 2; color: "white"; opacity: 0.25; visible: mouse.pressed }
            MouseArea {
                id: mouse
                anchors.fill: parent
                onClicked: {
                    page.app.tap();
                    page.picked(url);
                    pageStack.pop();
                }
                onPressAndHold: page.previewSrc = src
                onReleased: page.previewSrc = ""
                onCanceled: page.previewSrc = ""
            }
        }
    }

    // Hold-to-preview: one animation, centred over the grid.
    Rectangle {
        visible: page.previewSrc !== ""
        anchors.centerIn: grid
        width: 248; height: 248
        color: T.bgRaised
        radius: 6
        AnimatedImage {
            anchors.fill: parent
            anchors.margins: 4
            fillMode: Image.PreserveAspectFit
            asynchronous: true
            source: page.previewSrc !== "" && page.client ? page.client.mediaUrl(page.previewSrc) : ""
        }
    }

    BusyIndicator {
        anchors.centerIn: grid
        width: 48; height: 48
        running: visible
        visible: page.client && page.client.gifsLoading && page.client.gifModel.count === 0
    }
    Text {
        textFormat: Text.PlainText
        anchors.centerIn: grid
        width: parent.width - 48
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        visible: page.client && !page.client.gifsLoading && page.client.gifModel.count === 0
        text: page.client && page.client.gifsFailed ? "Couldn't load GIFs. Check the connection." : "No GIFs found."
        color: platformStyle.colorNormalMid
        font.pixelSize: T.fontNormal
    }
}
