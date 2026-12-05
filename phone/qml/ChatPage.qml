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
    property string replyText: ""
    property string photo: ""           // a picture to send with the next message (its path)
    property string editMid: ""         // your message being edited in the composer
    property string draftBeforeEdit: "" // the draft the edit pushed aside
    property bool editBusy: false
    property int editSession: 0
    property int newBelow: 0
    property bool atBottom: true
    property int menuIndex: -1
    property string channelId: ""       // this page's draft key, kept across hops
    property int draftConnection: -1    // client.connectionId the composer belongs to
    property bool settingText: false    // programmatic composer updates: no typing ping
    property bool appActive: Qt.application.active
    onAppActiveChanged: if (!appActive) page.saveDraft()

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
            MenuItem { text: "Pinned messages"; onClicked: { page.saveDraft(); page.app.openPins(); } }
            MenuItem { text: "Quick message…"; onClicked: page.openQuick("") }
            MenuItem { text: "Reload channel"; onClicked: page.client.openChannel(page.client.currentChannel, true) }
            MenuItem { text: "Reconnect"; onClicked: page.client.start() }
            MenuItem { text: "Connection settings"; onClicked: page.app.openSetup(false) }
            MenuItem { text: "Sign out of Discord"; onClicked: page.app.confirmSignOut() }
        }
    }

    ContextMenu {
        id: msgMenu
        property string author: ""
        property string authorId: ""
        property string body: ""
        property string mid: ""
        property string nonce: ""
        property string sendState: ""
        property string when: ""
        property string link: ""
        property bool systemMsg: false
        property bool mine: false
        property string raw: ""
        property string reactions: ""
        MenuLayout {
            MenuItem { text: msgMenu.when; onClicked: {} }
            MenuItem {
                text: "Reply"
                visible: msgMenu.sendState === "" && !msgMenu.systemMsg
                onClicked: {
                    if (page.editMid !== "") page.endEdit();
                    page.replyTo = msgMenu.mid;
                    page.replyAuthor = msgMenu.author;
                    page.replyText = msgMenu.body;
                    composer.forceActiveFocus();
                }
            }
            MenuItem {
                text: "Quick reply…"
                visible: msgMenu.sendState === "" && !msgMenu.systemMsg && !msgMenu.mine
                onClicked: page.openQuick(msgMenu.mid)
            }
            MenuItem {
                text: "React…"
                visible: msgMenu.sendState === ""
                onClicked: page.openReactions()
            }
            MenuItem {
                text: "Edit"
                visible: msgMenu.mine && msgMenu.sendState === "" && !msgMenu.systemMsg && msgMenu.raw !== ""
                onClicked: page.startEdit(msgMenu.mid, msgMenu.raw)
            }
            MenuItem {
                text: "Delete"
                visible: msgMenu.mine && msgMenu.sendState === "" && !msgMenu.systemMsg
                onClicked: {
                    deleteDialog.cid = page.client.currentChannel;
                    deleteDialog.mid = msgMenu.mid;
                    deleteDialog.open();
                }
            }
            MenuItem { text: "Copy text"; visible: msgMenu.body !== ""; onClicked: page.app.copy(msgMenu.body) }
            MenuItem {
                text: "Open link"
                visible: msgMenu.link !== ""
                onClicked: {
                    if (!Qt.openUrlExternally(msgMenu.link))
                        page.app.toast("Couldn't open the link.");
                }
            }
            MenuItem {
                text: "Mention " + msgMenu.author
                visible: msgMenu.sendState === "" && !msgMenu.systemMsg
                onClicked: {
                    // @Name only resolves for single-token names; use the raw Discord
                    // mention for names with spaces so the ping still works.
                    var id = msgMenu.authorId;
                    var token = (/\s/.test(msgMenu.author) && /^\d{1,20}$/.test(id))
                        ? "<@" + id + ">"
                        : "@" + msgMenu.author.replace(/\s/g, "");
                    composer.text = composer.text + token + " ";
                    composer.forceActiveFocus();
                }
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
        msgMenu.authorId = m.authorId;
        msgMenu.body = m.body;
        msgMenu.mid = m.mid;
        msgMenu.nonce = m.nonce;
        msgMenu.sendState = m.sendState;
        msgMenu.systemMsg = m.isSystem;
        msgMenu.mine = m.mine;
        msgMenu.raw = m.raw;
        msgMenu.reactions = m.reactions;
        msgMenu.when = m.sendState === "" ? "Sent " + U.fullTime(m.ts) : "Not sent yet";
        var url = /https?:\/\/[^\s<>"']+/.exec(m.body);
        msgMenu.link = url ? cleanLink(url[0]) : "";
        app.tap();
        msgMenu.open();
    }

    // ---- reactions: what the message has (yours can be removed), then a quick set.
    // Labels are :shortcodes: like everywhere else (Symbian fonts have no emoji).
    property variant quickReactions: [
        ["\uD83D\uDC4D", ":thumbs_up:"], ["\u2764\uFE0F", ":red_heart:"],
        ["\uD83D\uDE02", ":face_with_tears_of_joy:"], ["\uD83D\uDE2E", ":face_with_open_mouth:"],
        ["\uD83D\uDE22", ":crying_face:"], ["\uD83D\uDE4F", ":folded_hands:"],
        ["\uD83D\uDD25", ":fire:"], ["\uD83C\uDF89", ":party_popper:"]
    ]

    function openReactions() {
        reactModel.clear();
        var have = {}, rs = [];
        try { rs = msgMenu.reactions !== "" ? JSON.parse(msgMenu.reactions) : []; } catch (e) { rs = []; }
        for (var i = 0; i < rs.length; i++) {
            var r = rs[i];
            have[r.key] = true;
            var label = String(r.label).replace(/</g, "\u2039");   // never markup in a menu row
            reactModel.append({ name: (r.me ? "Remove " : "") + label + " (" + (r.n | 0) + ")", key: String(r.key), on: !!r.me });
        }
        for (var j = 0; j < quickReactions.length; j++) {
            var q = quickReactions[j];
            if (!have[q[0]]) reactModel.append({ name: q[1], key: q[0], on: false });
        }
        reactDialog.cid = page.client.currentChannel;
        reactDialog.mid = msgMenu.mid;
        reactDialog.selectedIndex = -1;
        reactDialog.open();
    }

    ListModel { id: reactModel }

    SelectionDialog {
        id: reactDialog
        property string cid: ""
        property string mid: ""
        titleText: "React"
        model: reactModel
        onAccepted: {
            if (selectedIndex < 0 || selectedIndex >= reactModel.count) return;
            var r = reactModel.get(selectedIndex);
            page.client.react(cid, mid, r.key, !r.on);
            page.app.tap();
        }
    }

    // ---- quick replies (Discord's Wear OS app): one tap sends a canned answer, as a
    // reply to the long-pressed message or on its own. :shortcodes: become emoji.
    ListModel {
        id: quickModel
        ListElement { name: "OK" }
        ListElement { name: "Yes" }
        ListElement { name: "No" }
        ListElement { name: "Thanks!" }
        ListElement { name: "Haha :face_with_tears_of_joy:" }
        ListElement { name: "Sounds good :thumbs_up:" }
        ListElement { name: "On my way" }
        ListElement { name: "Can't talk right now" }
        ListElement { name: "Talk later?" }
        ListElement { name: "brb" }
    }

    function openQuick(mid) {
        if (editMid !== "") endEdit();
        quickDialog.cid = page.client.currentChannel;
        quickDialog.mid = mid;
        quickDialog.titleText = mid !== "" ? "Quick reply" : "Quick message";
        quickDialog.selectedIndex = -1;
        quickDialog.open();
    }

    SelectionDialog {
        id: quickDialog
        property string cid: ""
        property string mid: ""
        model: quickModel
        onAccepted: {
            if (selectedIndex < 0 || selectedIndex >= quickModel.count) return;
            // send() posts to the open channel: never to another one swiped to meanwhile.
            if (cid !== page.client.currentChannel) return;
            if (page.client.send(quickModel.get(selectedIndex).name, mid)) {
                page.app.tap();
                page.jumpToEnd();
            }
        }
    }

    QueryDialog {
        id: deleteDialog
        property string cid: ""
        property string mid: ""
        titleText: "Delete message?"
        message: "It's deleted for everyone in the channel. This can't be undone."
        acceptButtonText: "Delete"
        rejectButtonText: "Cancel"
        onAccepted: {
            if (page.editMid === mid) page.endEdit();
            page.client.deleteMessage(cid, mid);
        }
    }

    // ---- editing your own message in the composer
    function startEdit(mid, raw) {
        if (editMid === "") draftBeforeEdit = composer.text;
        editSession++;
        editBusy = false;
        editMid = mid;
        replyTo = "";
        replyAuthor = "";
        replyText = "";
        setComposerText(raw);
        composer.forceActiveFocus();
        composer.cursorPosition = composer.text.length;
    }

    function endEdit() {
        editSession++;
        editMid = "";
        editBusy = false;
        setComposerText(draftBeforeEdit);
        draftBeforeEdit = "";
    }

    function cleanLink(url) {
        var depth = 0, end = 0;
        for (var i = 0; i < url.length; i++) {
            var ch = url.charAt(i);
            if (ch === "(") depth++;
            else if (ch === ")") {
                if (depth === 0) continue;
                depth--;
            } else if (/[.,;:!?]/.test(ch)) continue;
            end = i + 1;
        }
        return url.substring(0, end);
    }

    function ownsComposer() {
        // `client` is set once per page; a connection or account change bumps its id.
        return client && client.connectionId === draftConnection;
    }

    function saveDraft() {
        // After sign-out the drafts have been wiped on purpose; don't put this one back.
        if (channelId === "" || !ownsComposer() || !client.signedIn) return;
        client.setDraft(channelId, editMid !== "" ? draftBeforeEdit : composer.text);
    }

    function setComposerText(t) {
        page.settingText = true;
        composer.text = t;
        page.settingText = false;
    }

    function syncComposer() {
        if (!client || status !== PageStatus.Active) return;
        var cid = client.currentChannel;
        if (ownsComposer() && channelId === cid) return;
        saveDraft();
        channelId = cid;
        draftConnection = client.connectionId;
        editSession++;
        editMid = "";
        editBusy = false;
        draftBeforeEdit = "";
        replyTo = "";
        replyAuthor = "";
        replyText = "";
        photo = "";                  // a picture chosen for another conversation
        setComposerText(cid !== "" ? client.draft(cid) : "");
        if (!showFocus()) jumpToEnd();
    }

    function hop(delta) {
        var cid = client.neighbor(delta);
        if (cid === "") return;
        app.tap();
        client.openChannel(cid);
    }

    function sendNow() {
        if (!ownsComposer() || channelId !== client.currentChannel) {
            // The channel or account changed under the composer: show the right one,
            // keep what was typed, and send nothing until asked again.
            var typed = composer.text;
            syncComposer();
            if (typed !== "") setComposerText(typed);
            app.toast("Check the channel, then send again.");
            return;
        }
        if (editMid !== "") {
            if (editBusy) return;          // Enter while the save is in flight
            if (U.trim(composer.text) === "") {
                app.toast("To remove the message, use Delete.");
                return;
            }
            var mid = editMid;
            var session = editSession;
            editBusy = true;
            client.editMessage(channelId, mid, composer.text, function (ok) {
                if (page.editSession !== session || page.editMid !== mid) return;
                page.editBusy = false;
                if (ok) page.endEdit();
            });
            app.tap();
            return;
        }
        if (client.send(composer.text, replyTo, photo)) {
            composer.text = "";
            client.setDraft(page.channelId, "");
            replyTo = "";
            replyText = "";
            photo = "";
            app.tap();
            jumpToEnd();
        }
    }

    function pickPhoto() {
        var picker = pageStack.push(Qt.resolvedUrl("PhotoPickerPage.qml"), app.pages({}));
        var cid = channelId;
        picker.picked.connect(function (path) {
            if (page.channelId === cid) page.photo = path;   // still the same conversation
        });
    }

    // Opened from Mentions: centre that message if it's among the loaded ones.
    function showFocus() {
        if (!client || client.focusMid === "" || client.messageModel.count === 0) return false;
        var i = client.indexOfMid(client.focusMid);
        client.focusMid = "";
        if (i < 0) return false;
        focusIndex = i;
        list.positionViewAtIndex(i, ListView.Center);
        settle.restart();
        return true;
    }

    function jumpToEnd() {
        focusIndex = -1;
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
        onReloaded: if (!page.showFocus()) page.jumpToEnd()
        onChannelOpened: page.syncComposer()
    }

    // Second pass after layout settles (text wrapping is measured lazily).
    Timer {
        id: settle
        interval: 60
        onTriggered: {
            if (page.focusIndex >= 0 && page.focusIndex < list.count) list.positionViewAtIndex(page.focusIndex, ListView.Center);
            else list.positionViewAtEnd();
            page.updateAtBottom();
        }
    }
    property int focusIndex: -1         // a message being shown (from Mentions), else -1

    Component.onCompleted: syncComposer()
    onStatusChanged: {
        if (!client) return;
        client.chatVisible = (status === PageStatus.Active);
        if (status === PageStatus.Active) {
            syncComposer();
            client.scheduleRead();
        } else saveDraft();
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
            enabled: page.client && page.client.neighbor(-1) !== ""
            opacity: enabled ? 1 : 0.25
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
            enabled: page.client && page.client.neighbor(1) !== ""
            opacity: enabled ? 1 : 0.25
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
        visible: opacity > 0 && page.client && page.client.neighbor(-1) !== ""
        text: "‹ prev"
        color: platformStyle.colorNormalLight; font.pixelSize: T.fontSmall; font.bold: true
    }
    Text {
        textFormat: Text.PlainText  // remote strings: never auto-detect rich text
        anchors.verticalCenter: swiper.verticalCenter
        anchors.right: parent.right; anchors.rightMargin: 12
        opacity: Math.min(1, swiper.contentX / 80)
        visible: opacity > 0 && page.client && page.client.neighbor(1) !== ""
        text: "next ›"
        color: platformStyle.colorNormalLight; font.pixelSize: T.fontSmall; font.bold: true
    }

    Skeleton {
        x: T.pad; y: header.height + 50
        width: parent.width - 2 * T.pad
        visible: page.client && page.client.loadingMessages
                 && page.client.connState !== "offline" && page.client.connState !== "auth"
    }

    // Launch straight into a conversation while the relay/Discord is down: don't sit
    // on a pulsing skeleton forever, say what is wrong and offer the fix.
    Column {
        visible: page.client && !page.client.bootstrapped
                 && (page.client.connState === "offline" || page.client.connState === "auth")
        anchors.centerIn: swiper
        width: parent.width - 48
        spacing: 12
        Text {
            textFormat: Text.PlainText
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
            textFormat: Text.PlainText
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            text: page.client && page.client.connState === "auth" ? "Check RELAY_KEY in the relay's .env."
                : page.client && page.client.directBroken ? "This build's in-app relay failed to load. Use relay mode in Connection settings."
                : "Retrying automatically."
            color: platformStyle.colorNormalMid
            font.pixelSize: T.fontSmall
        }
        Button { width: parent.width; visible: !(page.client && page.client.directBroken); text: "Retry now"; onClicked: page.client.start() }
        Button { width: parent.width; text: "Connection settings"; onClicked: page.app.openSetup(false) }
    }

    Column {
        visible: page.client && page.client.messagesFailed && !page.client.loadingMessages
                 && page.client.messageModel.count === 0
        anchors.centerIn: swiper
        width: parent.width - 48
        spacing: 12
        Text {
            textFormat: Text.PlainText
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            text: "Couldn't load this channel."
            color: platformStyle.colorNormalLight
            font.pixelSize: T.fontLarge
            font.bold: true
        }
        Text {
            textFormat: Text.PlainText
            width: parent.width
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            text: "Check the connection and try again."
            color: platformStyle.colorNormalMid
            font.pixelSize: T.fontSmall
        }
        Button {
            width: parent.width
            text: "Try again"
            onClicked: page.client.openChannel(page.client.currentChannel, true)
        }
    }

    Column {
        visible: page.client && page.client.bootstrapped && !page.client.loadingMessages
                 && !page.client.messagesFailed && page.client.messageModel.count === 0
        anchors.centerIn: swiper
        spacing: 8
        Text {
            textFormat: Text.PlainText
            anchors.horizontalCenter: parent.horizontalCenter
            text: page.client ? (page.client.currentChannelPrefix !== "" ? page.client.currentChannelPrefix : "@") : "#"
            color: platformStyle.colorNormalDark; font.pixelSize: 64; font.bold: true
        }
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
                visible: page.replyTo !== "" || page.editMid !== ""
                width: parent.width
                height: visible ? 30 : 0
                Text {
                    textFormat: Text.PlainText  // remote strings: never auto-detect rich text
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.left: parent.left; anchors.right: cancelReply.left
                    text: page.editMid !== "" ? "Editing your message"
                          : "Replying to " + page.replyAuthor
                            + (page.replyText !== "" ? ": " + page.replyText : "")
                    elide: Text.ElideRight
                    color: platformStyle.colorNormalMid; font.pixelSize: T.fontSmall
                }
                MouseArea {
                    id: cancelReply
                    anchors.right: parent.right
                    width: 48; height: parent.height
                    onClicked: {
                        if (page.editMid !== "") page.endEdit();
                        else { page.replyTo = ""; page.replyText = ""; }
                    }
                    Text { textFormat: Text.PlainText; anchors.centerIn: parent; text: "×"; color: platformStyle.colorNormalMid; font.pixelSize: 26 }
                }
            }

            // The picture that goes with the next message: a thumbnail, tap × to drop it.
            Item {
                visible: page.photo !== "" && page.editMid === ""
                width: parent.width
                height: visible ? 56 : 0
                Image {
                    id: photoThumb
                    width: 48; height: 48
                    anchors.verticalCenter: parent.verticalCenter
                    sourceSize.width: 48; sourceSize.height: 48
                    fillMode: Image.PreserveAspectCrop
                    clip: true
                    asynchronous: true
                    source: page.photo !== "" ? U.fileUrl(page.photo) : ""
                    Rectangle { anchors.fill: parent; color: T.skeleton; visible: photoThumb.status !== Image.Ready }
                }
                Text {
                    textFormat: Text.PlainText
                    anchors.left: photoThumb.right; anchors.leftMargin: 10
                    anchors.right: dropPhoto.left
                    anchors.verticalCenter: parent.verticalCenter
                    text: "Photo attached. Add a caption or send it."
                    elide: Text.ElideRight
                    color: platformStyle.colorNormalMid; font.pixelSize: T.fontSmall
                }
                MouseArea {
                    id: dropPhoto
                    anchors.right: parent.right
                    width: 48; height: parent.height
                    onClicked: page.photo = ""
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
                ToolButton {
                    id: attachBtn
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    visible: page.editMid === ""
                    width: visible ? T.touch : 0
                    iconSource: "toolbar-add"
                    flat: true
                    onClicked: page.pickPhoto()
                }
                TextField {
                    id: composer
                    anchors.left: attachBtn.right
                    anchors.right: sendBtn.left; anchors.rightMargin: 6
                    anchors.verticalCenter: parent.verticalCenter
                    height: T.touch
                    placeholderText: "Message " + (page.client ? page.client.currentChannelPrefix + page.client.currentChannelName : "")
                    onTextChanged: if (!page.settingText && page.editMid === "" && text !== "" && page.client) page.client.composing()
                    Keys.onReturnPressed: page.sendNow()
                    Keys.onEnterPressed: page.sendNow()
                }
                Button {
                    id: sendBtn
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: 76
                    height: T.touch
                    text: page.editMid !== "" ? "Save" : "Send"
                    enabled: (U.trim(composer.text) !== "" || (page.photo !== "" && page.editMid === "")) && !page.editBusy
                    onClicked: page.sendNow()
                }
            }
        }
    }
}
