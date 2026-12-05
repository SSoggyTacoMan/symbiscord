// Pick a picture to send: the phone's photos, newest first, three to a row.
// Thumbnails decode at thumbnail size (JPEG DCT scaling via sourceSize), so even a
// 12 MP photo costs little. The chosen picture is shrunk to a small JPEG when sent.
import QtQuick 1.1
import com.nokia.symbian 1.1
import "js/theme.js" as T
import "js/util.js" as U

Page {
    id: page
    property variant client
    property variant app
    objectName: "photos"
    orientationLock: PageOrientation.LockPortrait

    signal picked(string path)

    tools: ToolBarLayout {
        ToolButton { iconSource: "toolbar-back"; onClicked: pageStack.pop() }
    }

    Rectangle { anchors.fill: parent; color: T.bgChat }

    PageHeader { id: header; title: "Send a photo"; client: page.client }

    GridView {
        id: grid
        anchors.top: header.bottom
        anchors.bottom: parent.bottom
        width: parent.width
        clip: true
        cellWidth: Math.floor(width / 3)
        cellHeight: cellWidth
        cacheBuffer: cellHeight * 2
        model: page.client ? page.client.galleryModel : null

        delegate: Item {
            width: grid.cellWidth
            height: grid.cellHeight
            Image {
                id: thumb
                anchors.fill: parent
                anchors.margins: 2
                sourceSize.width: grid.cellWidth
                sourceSize.height: grid.cellHeight
                fillMode: Image.PreserveAspectCrop
                clip: true
                asynchronous: true
                smooth: false
                source: U.fileUrl(path)
                Rectangle { anchors.fill: parent; color: T.skeleton; visible: thumb.status !== Image.Ready }
            }
            Rectangle { anchors.fill: parent; anchors.margins: 2; color: "white"; opacity: 0.25; visible: mouse.pressed }
            MouseArea {
                id: mouse
                anchors.fill: parent
                onClicked: {
                    page.app.tap();
                    page.picked(path);
                    pageStack.pop();
                }
            }
        }
    }
    ScrollDecorator { flickableItem: grid }

    BusyIndicator {
        anchors.centerIn: parent
        visible: page.client && page.client.galleryScanning && grid.count === 0
        running: visible
    }

    Text {
        textFormat: Text.PlainText
        visible: page.client && !page.client.galleryScanning && grid.count === 0
        anchors.centerIn: parent
        width: parent.width - 48
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        text: "No photos found.\nPictures in Images on the phone or the memory card show up here."
        color: platformStyle.colorNormalMid
        font.pixelSize: T.fontNormal
    }

    Component.onCompleted: if (page.client) page.client.scanGallery()
}
