// The conversation. Header (channel, typing), virtualized message list,
// composer. Swipe left/right to hop channels; long-press a message for actions.
import QtQuick 1.1
import com.nokia.symbian 1.1
import "js/theme.js" as T
import "js/util.js" as U

Page {
    id: page
    property variant client
    property variant app
    objectName: "chat"
    orientationLock: PageOrientation.LockPortrait

    property string replyTo: ""
    property string replyAuthor: ""
    property int newBelow: 0
    property bool atBottom: true
    property int menuIndex: -1

    // Split-screen virtual keyboard (Belle): keep the composer above it.
    property int kbHeight: (typeof inputContext !== "undefined" && inputContext.visible) ? inputContext.height : 0

    tools: ToolBarLayout {
        ToolButton { iconSource: "toolbar-back"; onClicked: { page.saveDraft(); pageStack.pop(); } }
        ToolButton { iconSource: "toolbar-menu"; onClicked: menu.open() }
    }

    Menu {
        id: menu
        content: MenuLayout {
            MenuItem { text: "Jump to latest"; onClicked: page.jumpToEnd() }
            MenuItem { text: "Reload channel"; onClicked: page.client.openChannel(page.client.currentChannel, true) }
            MenuItem { text: "Reconnect"; onClicked: page.client.start() }
            MenuItem { text: "Connection settings"; onClicked: page.app.openSetup(false) }
        }
    }

    ContextMenu {
        id: msgMenu
        property string author: ""
        property string body: ""
        property string mid: ""
        property string nonce: ""
        property string sendState: ""
        property string when: ""
        MenuLayout {
            MenuItem { text: msgMenu.when; onClicked: {} }
            MenuItem {
                text: "Reply"
                visible: msgMenu.sendState === ""
                onClicked: { page.replyTo = msgMenu.mid; page.replyAuthor = msgMenu.author; composer.forceActiveFocus(); }
            }
            MenuItem { text: "Copy text"; onClicked: page.app.copy(msgMenu.body) }
            MenuItem {
                text: "Mention " + msgMenu.author
                visible: msgMenu.sendState === ""
                onClicked: { composer.text = composer.text + "@" + msgMenu.author.replace(/\s/g, "") + " "; composer.forceActiveFocus(); }
            }
            MenuItem {
                text: "Retry sending"
                visible: msgMenu.sendState === "failed" || msgMenu.sendState === "queued"
                onClicked: page.client.retry(msgMenu.nonce)
            }
            MenuItem {
                text: "Discard"
                visible: msgMenu.sendState === "failed" || msgMenu.sendState === "queued"
                onClicked: page.client.discard(msgMenu.nonce)
            }
        }
    }

    function openMenu(i) {
        var m = client.messageModel.get(i);
        msgMenu.author = m.author;
        msgMenu.body = m.body;
        msgMenu.mid = m.mid;
        msgMenu.nonce = m.nonce;
        msgMenu.sendState = m.sendState;
        msgMenu.when = m.sendState === "" ? "Sent " + U.fullTime(m.ts) : "Not sent yet";
        app.tap();
        msgMenu.open();
    }

    function saveDraft() { client.setDraft(client.currentChannel, composer.text); }

    function hop(delta) {
        var cid = client.neighbor(delta);
        if (cid === "") return;
        app.tap();
        saveDraft();
        replyTo = "";
        client.openChannel(cid);
        composer.text = client.draft(cid);
    }

    function sendNow() {
        if (client.send(composer.text, replyTo)) {
            composer.text = "";
            client.setDraft(client.currentChannel, "");
            replyTo = "";
            app.tap();
        }
    }

    function jumpToEnd() {
        list.positionViewAtEnd();
        settle.restart();
        newBelow = 0;
    }

    function updateAtBottom() {
        var bottom = list.contentHeight <= list.height || list.contentY + list.height >= list.contentHeight - 40;
        if (bottom !== atBottom) atBottom = bottom;
        if (client) client.viewerAtBottom = bottom;
        if (bottom) newBelow = 0;
    }

    Connections {
        target: page.client
        onAppended: {
            if (page.atBottom || mine) page.jumpToEnd();
            else page.newBelow += count;
        }
        onPrepended: list.positionViewAtIndex(count, ListView.Beginning)
        onReloaded: page.jumpToEnd()
    }

    // Second pass after layout settles (text wrapping is measured lazily).
    Timer { id: settle; interval: 60; onTriggered: { list.positionViewAtEnd(); page.updateAtBottom(); } }

    Component.onCompleted: composer.text = client.draft(client.currentChannel)
    onStatusChanged: {
        if (!client) return;
        client.chatVisible = (status === PageStatus.Active);
        if (status === PageStatus.Active) client.scheduleRead();
    }

    Rectangle { anchors.fill: parent; color: T.bgChat }

    // ---- header ----------------------------------------------------------------
    Rectangle {
        id: header
        width: parent.width
        height: 60
        color: T.bgChat
        z: 3
        Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: T.line }

        MouseArea {
            id: prevArea
            width: 48; height: parent.height
            onClicked: page.hop(-1)
            Text { textFormat: Text.PlainText; anchors.centerIn: parent; text: "‹"; color: prevArea.pressed ? platformStyle.colorNormalLight : platformStyle.colorNormalDark; font.pixelSize: 34 }
        }
        Column {
            anchors.left: prevArea.right
            anchors.right: nextArea.left
            anchors.verticalCenter: parent.verticalCenter
            spacing: 1
            Text {
                textFormat: Text.PlainText  // remote strings: never auto-detect rich text
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                text: (page.client ? page.client.currentChannelPrefix + page.client.currentChannelName : "")
                elide: Text.ElideRight
                color: platformStyle.colorNormalLight
                font.pixelSize: T.fontLarge
                font.bold: true
            }
            Text {
                textFormat: Text.PlainText  // remote strings: never auto-detect rich text
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                property bool typing: page.client && page.client.typingText !== ""
                text: !page.client ? "" : typing ? page.client.typingText
                      : page.client.currentTopic !== "" ? page.client.currentTopic : page.client.currentGuildName
                elide: Text.ElideRight
                color: typing ? T.link : platformStyle.colorNormalMid
                font.pixelSize: T.fontTiny
                font.italic: typing
            }
        }
        MouseArea {
            id: nextArea
            anchors.right: parent.right
            width: 48; height: parent.height
            onClicked: page.hop(1)
            Text { textFormat: Text.PlainText; anchors.centerIn: parent; text: "›"; color: nextArea.pressed ? platformStyle.colorNormalLight : platformStyle.colorNormalDark; font.pixelSize: 34 }
        }
    }

    StatusPill {
        client: page.client
        anchors.top: header.bottom; anchors.topMargin: 8
        anchors.horizontalCenter: parent.horizontalCenter
        z: 3
    }

    // ---- messages (inside a horizontal rubber-band Flickable for channel swipes) ----
    Flickable {
        id: swiper
        anchors.top: header.bottom
        anchors.bottom: composerBar.top
        width: parent.width
        contentWidth: width
        contentHeight: height
        flickableDirection: Flickable.HorizontalFlick
        boundsBehavior: Flickable.DragAndOvershootBounds
        clip: true
        // Remember the furthest sideways pull, decide when the gesture ends.
        // (Uses only Qt Quick 1.0 Flickable API, so it works on every Belle Qt.)
        property real pull: 0
        onContentXChanged: if (Math.abs(contentX) > Math.abs(pull)) pull = contentX
        onMovementEnded: {
            var p = pull;
            pull = 0;
            if (p < -70) page.hop(-1);
            else if (p > 70) page.hop(1);
        }

        ListView {
            id: list
            width: swiper.width
            height: swiper.height
            model: page.client ? page.client.messageModel : null
            cacheBuffer: 800
            boundsBehavior: Flickable.DragAndOvershootBounds
            delegate: MessageDelegate {
                client: page.client
                onLongPressed: page.openMenu(index)
            }
            header: Item {
                width: list.width
                height: page.client && !page.client.moreBefore && page.client.messageModel.count > 0 ? 72 : 44
                BusyIndicator {
                    anchors.centerIn: parent
                    width: 28; height: 28
                    running: page.client && page.client.loadingOlder
                    visible: running
                }
                Text {
                    textFormat: Text.PlainText  // remote strings: never auto-detect rich text
                    visible: page.client && !page.client.moreBefore && page.client.messageModel.count > 0
                    anchors.centerIn: parent
                    text: "This is the start of " + (page.client ? page.client.currentChannelPrefix + page.client.currentChannelName : "")
                    color: platformStyle.colorNormalMid
                    font.pixelSize: T.fontSmall
                }
            }
            footer: Item { width: list.width; height: 8 }
            onContentYChanged: {
                page.updateAtBottom();
                if (contentY < 300 && movingVertically && page.client) page.client.loadOlder();
            }
            onContentHeightChanged: page.updateAtBottom()
        }
    }

    // Swipe hints that fade in as you pull sideways.
    Text {
        textFormat: Text.PlainText  // remote strings: never auto-detect rich text
        anchors.verticalCenter: swiper.verticalCenter
        x: 12
        opacity: Math.min(1, -swiper.contentX / 80)
        visible: opacity > 0
        text: "‹ prev"
        color: platformStyle.colorNormalLight; font.pixelSize: T.fontSmall; font.bold: true
    }
    Text {
        textFormat: Text.PlainText  // remote strings: never auto-detect rich text
        anchors.verticalCenter: swiper.verticalCenter
        anchors.right: parent.right; anchors.rightMargin: 12
        opacity: Math.min(1, swiper.contentX / 80)
        visible: opacity > 0
        text: "next ›"
        color: platformStyle.colorNormalLight; font.pixelSize: T.fontSmall; font.bold: true
    }

    Skeleton {
        x: T.pad; y: header.height + 50
        width: parent.width - 2 * T.pad
        visible: page.client && page.client.loadingMessages
    }

    Column {
        visible: page.client && !page.client.loadingMessages && page.client.messageModel.count === 0
        anchors.centerIn: swiper
        spacing: 8
        Text { textFormat: Text.PlainText; anchors.horizontalCenter: parent.horizontalCenter; text: "#"; color: platformStyle.colorNormalDark; font.pixelSize: 64; font.bold: true }
        Text { textFormat: Text.PlainText; anchors.horizontalCenter: parent.horizontalCenter; text: "No messages yet"; color: platformStyle.colorNormalLight; font.pixelSize: T.fontLarge; font.bold: true }
        Text { textFormat: Text.PlainText; anchors.horizontalCenter: parent.horizontalCenter; text: "Say hi!"; color: platformStyle.colorNormalMid; font.pixelSize: T.fontNormal }
    }

    // "N new messages" jump pill when scrolled up and history advances.
    Rectangle {
        visible: page.newBelow > 0 && !page.atBottom
        anchors.bottom: composerBar.top; anchors.bottomMargin: 10
        anchors.horizontalCenter: parent.horizontalCenter
        width: jumpText.paintedWidth + 32; height: 36; radius: 18
        color: T.accent
        smooth: true
        Text {
            textFormat: Text.PlainText  // remote strings: never auto-detect rich text
            id: jumpText
            anchors.centerIn: parent
            text: page.newBelow + (page.newBelow === 1 ? " new message ↓" : " new messages ↓")
            color: "white"; font.pixelSize: T.fontSmall; font.bold: true
        }
        MouseArea { anchors.fill: parent; onClicked: { page.app.tap(); page.jumpToEnd(); } }
    }

    // ---- composer ----------------------------------------------------------------
    Rectangle {
        id: composerBar
        width: parent.width
        anchors.bottom: parent.bottom
        anchors.bottomMargin: page.kbHeight
        height: composerCol.height + 12
        color: T.bgChat
        Rectangle { width: parent.width; height: 1; color: T.line }

        Column {
            id: composerCol
            x: 8; y: 6
            width: parent.width - 16
            spacing: 4

            Item {
                visible: page.replyTo !== ""
                width: parent.width
                height: visible ? 30 : 0
                Text {
                    textFormat: Text.PlainText  // remote strings: never auto-detect rich text
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.left: parent.left; anchors.right: cancelReply.left
                    text: "Replying to " + page.replyAuthor
                    elide: Text.ElideRight
                    color: platformStyle.colorNormalMid; font.pixelSize: T.fontSmall
                }
                MouseArea {
                    id: cancelReply
                    anchors.right: parent.right
                    width: 48; height: parent.height
                    onClicked: page.replyTo = ""
                    Text { textFormat: Text.PlainText; anchors.centerIn: parent; text: "×"; color: platformStyle.colorNormalMid; font.pixelSize: 26 }
                }
            }

            Text {
                textFormat: Text.PlainText  // remote strings: never auto-detect rich text
                visible: page.client && page.client.rateNote !== ""
                width: parent.width
                text: page.client ? page.client.rateNote : ""
                color: T.orange; font.pixelSize: T.fontTiny
            }

            Item {
                width: parent.width
                height: Math.max(composer.height, sendBtn.height)
                TextField {
                    id: composer
                    anchors.left: parent.left
                    anchors.right: sendBtn.left; anchors.rightMargin: 6
                    anchors.verticalCenter: parent.verticalCenter
                    placeholderText: "Message " + (page.client ? page.client.currentChannelPrefix + page.client.currentChannelName : "")
                    onTextChanged: if (text !== "" && page.client) page.client.composing()
                    Keys.onReturnPressed: page.sendNow()
                    Keys.onEnterPressed: page.sendNow()
                }
                Button {
                    id: sendBtn
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: 76
                    text: "Send"
                    enabled: U.trim(composer.text) !== ""
                    onClicked: page.sendNow()
                }
            }
        }
    }
}
