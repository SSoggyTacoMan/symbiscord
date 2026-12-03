// Title strip under the status bar, shared by the list pages. Belle style: black,
// left-aligned title in the platform's large font, a hairline above the content.
import QtQuick 1.1
import com.nokia.symbian 1.1
import "js/theme.js" as T

Rectangle {
    id: header
    property alias title: titleText.text
    property variant client

    width: parent ? parent.width : 360
    height: T.touch
    color: T.bgChat
    z: 2

    Text {
        id: titleText
        textFormat: Text.PlainText  // remote strings: never auto-detect rich text
        anchors.left: parent.left; anchors.leftMargin: platformStyle.paddingLarge
        anchors.right: pill.left; anchors.rightMargin: platformStyle.paddingMedium
        anchors.verticalCenter: parent.verticalCenter
        elide: Text.ElideRight
        color: platformStyle.colorNormalLight
        font.family: platformStyle.fontFamilyRegular
        font.pixelSize: platformStyle.fontSizeLarge + 2
    }
    StatusPill {
        id: pill
        client: header.client
        anchors.right: parent.right; anchors.rightMargin: platformStyle.paddingLarge
        anchors.verticalCenter: parent.verticalCenter
    }
    Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: T.line }
}
