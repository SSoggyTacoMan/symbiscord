// One chat message. Performance rules followed here (680 MHz ARM11, Qt 4 raster/OpenVG):
//  * Shallow tree, no Loaders, no clip, no per-item timers or animations.
//  * Images: asynchronous, fixed sourceSize, smooth off. The relay sends JPEGs at
//    the exact display size with round avatars pre-baked, so nothing is scaled or masked here.
//  * Text.StyledText (cheap tag subset) instead of RichText (full HTML layout engine).
//  * Grouped follow-ups skip avatar + header entirely.
//  * GIFs show their still; a tap animates that one (only one plays at a time), via a
//    Loader that is empty for every other row.
import QtQuick 1.1
import com.nokia.symbian 1.1
import "js/theme.js" as T
import "js/util.js" as U

Item {
    id: row
    property variant client
    signal longPressed()
    signal replyTapped()
    signal touched()            // finger down: the chat's swipe acts on this row
    signal untouched()          // finger up without a swipe (a swipe cancels the press instead)
    property real slide: 0      // how far a swipe has pulled this row left (0 for every other row)

    // A vertical ListView only sets y, so x is free for the swipe.
    x: -slide
    width: ListView.view ? ListView.view.width : 360
    height: content.y + content.height + 6

    // A message that just arrived at the bottom slides in once; history never animates.
    Component.onCompleted: {
        if (!client || !ListView.view || index !== ListView.view.count - 1 || !client.viewerAtBottom) return;
        if (new Date().getTime() / 1000 - ts > 15 && sendState === "") return;
        arrive.start();
    }
    ParallelAnimation {
        id: arrive
        NumberAnimation { target: row; property: "opacity"; from: 0; to: 1; duration: 180 }
        NumberAnimation { target: content; property: "x"; from: content.x + 24; to: content.x; duration: 180; easing.type: Easing.OutQuad }
    }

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
            id: replyLine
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

            Loader {
                id: anim
                anchors.fill: parent
                sourceComponent: gif !== "" && row.client && row.client.playingGif === mid ? animComp : undefined
            }
            Component {
                id: animComp
                AnimatedImage {
                    source: row.client ? row.client.mediaUrl(gif) : ""
                    fillMode: Image.PreserveAspectFit
                    playing: Qt.application.active
                    asynchronous: true
                    smooth: false
                }
            }
            // "GIF" tag on the still; it turns into a spinner while the animation loads.
            Rectangle {
                visible: gif !== "" && (anim.status !== Loader.Ready || anim.item.status !== Image.Ready)
                anchors.left: parent.left; anchors.bottom: parent.bottom; anchors.margins: 6
                width: 40; height: 22; radius: 4
                color: "#000000"
                opacity: 0.75
                Text {
                    textFormat: Text.PlainText
                    anchors.centerIn: parent
                    text: anim.status === Loader.Ready ? "…" : "GIF"
                    color: "white"; font.pixelSize: 12; font.bold: true
                }
            }
        }

        // Voice message: play/pause, waveform (filled up to where it's playing), length.
        Item {
            id: voiceRow
            property bool active: row.client && row.client.playingVoice === mid && mid !== ""
            property real progress: active && row.client.voiceDur > 0 ? row.client.voicePos / row.client.voiceDur : 0
            visible: voice !== "" || voiceLocal !== ""
            width: Math.min(parent.width, 260)
            height: visible ? 44 : 0
            Rectangle { anchors.fill: parent; radius: 22; color: T.bgRaised }
            ToolButton {
                id: playBtn
                x: 2; anchors.verticalCenter: parent.verticalCenter
                width: 40; height: 40
                flat: true
                enabled: voice !== ""
                iconSource: voiceRow.active && row.client.voiceState === "playing"
                            ? "toolbar-mediacontrol-pause" : "toolbar-mediacontrol-play"
                onClicked: if (row.client) row.client.playVoice(mid, voice, voiceOpus)
                BusyIndicator {
                    anchors.centerIn: parent
                    width: 24; height: 24
                    visible: voiceRow.active && row.client.voiceState === "loading"
                    running: visible
                }
            }
            Row {
                id: bars
                anchors.left: playBtn.right; anchors.leftMargin: 8
                anchors.right: lenText.left; anchors.rightMargin: 8
                anchors.verticalCenter: parent.verticalCenter
                spacing: 2
                Repeater {
                    // Discord's waveform as 40 digits 1-9; a flat line when there's none.
                    model: voiceWave !== "" ? voiceWave.length : 20
                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: 2
                        height: voiceWave !== "" ? 3 + parseInt(voiceWave.charAt(index), 10) * 2.6 : 3
                        color: index < voiceRow.progress * (voiceWave !== "" ? voiceWave.length : 20)
                               ? "white" : platformStyle.colorNormalMid
                    }
                }
            }
            Text {
                id: lenText
                textFormat: Text.PlainText
                anchors.right: parent.right; anchors.rightMargin: 14
                anchors.verticalCenter: parent.verticalCenter
                text: U.duration(voiceRow.active && row.client.voicePos > 0 ? row.client.voicePos / 1000 : voiceSecs)
                color: platformStyle.colorNormalLight
                font.pixelSize: T.fontSmall
            }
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
                : voiceLocal !== "" && client && client.uploadPct >= 0 ? "Sending voice message… " + client.uploadPct + "%"
                : "Sending…"
            color: sendState === "failed" ? T.red : platformStyle.colorNormalMid
            font.pixelSize: T.fontTiny
            wrapMode: Text.Wrap
        }
    }

    MouseArea {
        id: mouse
        anchors.fill: parent
        onPressed: row.touched()
        onReleased: row.untouched()
        onPressAndHold: row.longPressed()
        onClicked: {
            // The row's one MouseArea also serves the reply line: no extra item per row.
            if (replyId !== "" && replyLine.visible) {
                var p = row.mapToItem(replyLine, mouse.x, mouse.y);
                if (p.y >= -6 && p.y <= replyLine.height + 6) { row.replyTapped(); return; }
            }
            if (sendState === "failed" && client) client.retry(nonce);
            else if (voice !== "" && client) client.playVoice(mid, voice, voiceOpus);
            else if (gif !== "" && client) client.playingGif = client.playingGif === mid ? "" : mid;
        }
    }
}
