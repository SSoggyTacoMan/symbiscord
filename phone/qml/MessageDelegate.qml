// One chat message. Performance rules followed here (680 MHz ARM11, Qt 4 raster/OpenVG):
//  * Shallow tree, no Loaders, no clip, no per-item timers or animations.
//  * Images: asynchronous, fixed sourceSize, smooth off. The relay sends JPEGs at
//    the exact display size with round avatars pre-baked, so nothing is scaled or masked here.
//  * Text.StyledText (cheap tag subset) instead of RichText (full HTML layout engine).
//  * Grouped follow-ups skip avatar + header entirely.
import QtQuick 1.1
import "js/theme.js" as T
import "js/util.js" as U

Item {
    id: row
    property variant client
    signal longPressed()

    width: ListView.view ? ListView.view.width : 360
    height: content.y + content.height + 6

    // ---- day separator -----------------------------------------------------
    Item {
        id: dayHeader
        width: parent.width
        height: day !== "" ? 36 : 0
        visible: day !== ""
        Rectangle { anchors.verticalCenter: parent.verticalCenter; x: T.pad; width: parent.width - 2 * T.pad; height: 1; color: T.line }
        Rectangle {
            anchors.centerIn: parent
            width: dayText.paintedWidth + 16; height: 22
            color: T.bgChat
            Text { textFormat: Text.PlainText; id: dayText; anchors.centerIn: parent; text: day; color: platformStyle.colorNormalMid; font.pixelSize: T.fontTiny; font.bold: true }
        }
    }

    // ---- backgrounds: mention highlight / press feedback -----------------------
    Rectangle {
        y: dayHeader.height
        width: parent.width
        height: parent.height - dayHeader.height
        color: mouse.pressed ? T.bgPressed : (hl ? T.bgMention : "transparent")
        Rectangle { visible: hl; width: 3; height: parent.height; color: T.barMention }
    }

    Image {
        id: avatarImg
        visible: !grouped
        x: T.pad
        y: content.y + 2
        width: T.avatar; height: T.avatar
        sourceSize.width: T.avatar; sourceSize.height: T.avatar
        source: grouped || !client ? "" : client.mediaUrl(avatar)
        asynchronous: true
        smooth: false
        // Placeholder disc while the JPEG streams in.
        Rectangle { anchors.fill: parent; radius: width / 2; color: T.skeleton; visible: avatarImg.status !== Image.Ready }
    }

    Column {
        id: content
        x: T.pad + T.avatar + 12
        y: dayHeader.height + (grouped ? 1 : 8)
        width: row.width - x - T.pad
        spacing: 3

        Item {
            visible: !grouped
            width: parent.width
            height: nameText.height
            Text {
                textFormat: Text.PlainText  // remote strings: never auto-detect rich text
                id: nameText
                width: Math.min(implicitWidth, parent.width - timeText.width - botTag.width - 16)
                text: author
                elide: Text.ElideRight
                color: authorColor !== "" ? authorColor : platformStyle.colorNormalLight
                font.pixelSize: T.fontNormal
                font.bold: true
            }
            Rectangle {
                id: botTag
                visible: bot
                width: visible ? 34 : 0; height: 18; radius: 3
                anchors.left: nameText.right; anchors.leftMargin: 6
                anchors.verticalCenter: nameText.verticalCenter
                color: T.accent
                Text { textFormat: Text.PlainText; anchors.centerIn: parent; text: "BOT"; color: "white"; font.pixelSize: 11; font.bold: true }
            }
            Text {
                textFormat: Text.PlainText  // remote strings: never auto-detect rich text
                id: timeText
                anchors.left: botTag.right; anchors.leftMargin: 8
                anchors.baseline: nameText.baseline
                text: U.clock(ts)
                color: platformStyle.colorNormalDark
                font.pixelSize: T.fontTiny
            }
        }

        Text {
            textFormat: Text.PlainText  // remote strings: never auto-detect rich text
            visible: replyAuthor !== ""
            width: parent.width
            text: "↳ " + replyAuthor + ": " + replyText
            elide: Text.ElideRight
            color: platformStyle.colorNormalMid
            font.pixelSize: T.fontSmall
        }

        Text {
            visible: bodyHtml !== ""
            width: parent.width
            text: bodyHtml + (edited ? ' <font color="#6d6f78">(edited)</font>' : "")
            textFormat: Text.StyledText
            wrapMode: Text.Wrap
            color: isSystem ? platformStyle.colorNormalMid : platformStyle.colorNormalLight
            font.pixelSize: T.fontNormal
            font.italic: isSystem
            opacity: sendState !== "" ? 0.55 : 1
        }

        Image {
            id: thumbImg
            visible: thumb !== ""
            width: visible ? Math.min(240, parent.width) : 0
            height: visible ? (thumbW > 0 && thumbH > 0 ? Math.round(width * Math.min(thumbH / thumbW, 1.4)) : 160) : 0
            source: thumb !== "" && client ? client.mediaUrl(thumb) : ""
            sourceSize.width: 240
            fillMode: Image.PreserveAspectFit
            asynchronous: true
            smooth: false
            Rectangle { anchors.fill: parent; color: T.skeleton; visible: thumbImg.status !== Image.Ready }
        }

        Text {
            textFormat: Text.PlainText  // remote strings: never auto-detect rich text
            visible: attachLabel !== ""
            width: parent.width
            text: "[file] " + attachLabel
            elide: Text.ElideMiddle
            color: T.link
            font.pixelSize: T.fontSmall
        }

        Item {
            visible: embedTitle !== "" || embedText !== ""
            width: parent.width
            height: visible ? embedCol.height + 12 : 0
            Rectangle { anchors.fill: parent; color: T.bgRaised; radius: 3 }
            Rectangle { width: 4; height: parent.height; color: embedColor !== "" ? embedColor : T.accent }
            Column {
                id: embedCol
                x: 12; y: 6
                width: parent.width - 20
                spacing: 2
                Text { textFormat: Text.PlainText; visible: embedTitle !== ""; width: parent.width; text: embedTitle; color: platformStyle.colorNormalLight; font.bold: true; font.pixelSize: T.fontSmall; wrapMode: Text.Wrap }
                Text { textFormat: Text.PlainText; visible: embedText !== ""; width: parent.width; text: embedText; color: platformStyle.colorNormalLight; font.pixelSize: T.fontSmall; wrapMode: Text.Wrap }
            }
        }

        // Reactions: one StyledText line built by util.js (labels escaped there); yours
        // are in the accent colour. Long-press, React… to add or remove one.
        Text {
            visible: reactLine !== ""
            width: parent.width
            text: reactLine
            textFormat: Text.StyledText
            wrapMode: Text.Wrap
            color: platformStyle.colorNormalMid
            font.pixelSize: T.fontSmall
        }

        Text {
            textFormat: Text.PlainText  // remote strings: never auto-detect rich text
            visible: sendState !== ""
            width: parent.width
            text: sendState !== "sending" ? sendNote
                : thumb !== "" && client && client.uploadPct >= 0 ? "Sending photo… " + client.uploadPct + "%"
                : "Sending…"
            color: sendState === "failed" ? T.red : platformStyle.colorNormalMid
            font.pixelSize: T.fontTiny
            wrapMode: Text.Wrap
        }
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        onPressAndHold: row.longPressed()
        onClicked: {
            if (sendState === "failed" && client) client.retry(nonce);
        }
    }
}
