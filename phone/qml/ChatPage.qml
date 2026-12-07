// The conversation. Header (channel, typing), virtualized message list,
// composer. Swipe a message left to reply (further on your own: edit), right to go back;
// long-press a message for actions.
import QtQuick 1.1
import com.nokia.symbian 1.1
import Symbiscord 1.0
import "js/theme.js" as T
import "js/util.js" as U
import "js/emoji.js" as Emo
import "js/emojibar.js" as EB
import "js/emojipics.js" as EP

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
            MenuItem {
                text: page.client && page.client.muteRev >= 0 && page.client.isMuted(page.client.currentChannel)
                      ? "Unmute notifications" : "Mute notifications"
                onClicked: page.app.toggleMute(page.client.currentChannel)
            }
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
        property string cid: ""
        MenuLayout {
            // One-tap reactions, like Discord's Wear OS app: your five most used (rankEmoji).
            // A plain MenuItem so the menu lays it out; the cells take the taps themselves.
            MenuItem {
                id: reactBar
                text: ""
                visible: msgMenu.sendState === "" && barModel.count > 0
                Row {
                    anchors.centerIn: parent
                    Repeater {
                        model: barModel
                        Item {
                            width: Math.floor(reactBar.width / 5)
                            height: reactBar.height
                            // Black like the pictures' baked-in background; a blurple ring: you reacted with it.
                            Rectangle {
                                anchors.centerIn: parent
                                width: 52; height: 44; radius: 10
                                color: cellArea.pressed ? T.bgPressed : T.bgChat
                                border.width: picked ? 2 : 0
                                border.color: T.accent
                            }
                            Image {
                                anchors.centerIn: parent
                                width: EP.SIZE; height: EP.SIZE
                                sourceSize.width: EP.SIZE; sourceSize.height: EP.SIZE
                                source: src
                                asynchronous: true
                                smooth: false
                            }
                            MouseArea {
                                id: cellArea
                                anchors.fill: parent
                                onClicked: page.reactFromBar(key, picked)
                            }
                        }
                    }
                }
            }
            MenuItem { text: msgMenu.when; onClicked: {} }
            MenuItem {
                text: "Reply"
                visible: msgMenu.sendState === "" && !msgMenu.systemMsg
                onClicked: page.startReply(msgMenu.mid, msgMenu.author, msgMenu.body)
            }
            MenuItem {
                text: "Quick reply…"
                visible: msgMenu.sendState === "" && !msgMenu.systemMsg && !msgMenu.mine
                onClicked: page.openQuick(msgMenu.mid)
            }
            MenuItem {
                text: "More reactions…"
                visible: msgMenu.sendState === ""
                onClicked: page.openReactions()
            }
            MenuItem {
                text: "Forward\u2026"
                visible: msgMenu.sendState === "" && !msgMenu.systemMsg
                onClicked: page.openForward()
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
        msgMenu.cid = client.currentChannel;
        fillReactBar(m.sendState === "" ? m.reactions : null);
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

    // ---- the reaction bar (top of the long-press menu)
    ListModel { id: barModel }    // key, src, picked (you reacted with it)

    // DECISION POINT for the owner: which five emoji the bar offers.
    // uses: {key: {n: times you reacted with it, t: last time (ms), g: server id for a
    // server's own emoji}}; defaults: the fallback keys, in order; guild: where you are.
    // Default: your most used first (ties: most recent), then the defaults. A server's own
    // emoji only shows in its server (elsewhere Discord wants Nitro).
    function rankEmoji(uses, defaults, guild, max) {
        var used = [];
        for (var k in uses) {
            var u = uses[k];
            if (!u || (u.g && u.g !== guild)) continue;
            used.push({ key: k, n: u.n | 0, t: u.t || 0 });
        }
        used.sort(function (a, b) { return b.n - a.n || b.t - a.t; });
        var out = [], seen = {};
        for (var i = 0; i < used.length && out.length < max; i++) {
            out.push(used[i].key);
            seen[EB.twemojiName(used[i].key)] = true;    // ❤ and ❤️ are one emoji
        }
        for (var j = 0; j < defaults.length && out.length < max; j++) {
            if (seen[EB.twemojiName(defaults[j])]) continue;
            out.push(defaults[j]);
        }
        return out;
    }

    function emojiSource(key) {
        var p = EB.picture(key, EP.BUNDLED, EP.BASE, EP.SIZE);
        return p.local ? p.local : page.client.mediaUrl(p.media);
    }

    function fillReactBar(reactionsJson) {
        barModel.clear();
        if (reactionsJson === null) return;
        var defaults = [];
        for (var i = 0; i < quickReactions.length; i++) defaults.push(quickReactions[i][0]);
        var keys = rankEmoji(client.emojiUses(), defaults, client.currentGuild, 5);
        var have = EB.mine(reactionsJson);
        for (var j = 0; j < keys.length; j++)
            barModel.append({ key: keys[j], src: emojiSource(keys[j]), picked: !!have[EB.reactionId(keys[j])] });
    }

    function reactFromBar(key, picked) {
        msgMenu.close();
        if (msgMenu.cid !== page.client.currentChannel) return;   // swiped away meanwhile
        page.client.react(msgMenu.cid, msgMenu.mid, key, !picked);
        page.app.tap();
    }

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
        // DMs have no server emoji of their own.
        if (page.client.currentGuild !== page.client.dmGuild)
            reactModel.append({ name: "Server emoji\u2026", key: "", on: false });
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
            if (r.key === "") { page.openServerEmojis(cid, mid); return; }
            page.client.react(cid, mid, r.key, !r.on);
            page.app.tap();
        }
    }

    // The server's custom emoji, shown by name: the dialog rows are plain text.
    // Animated ones only work with Nitro, so they're marked.
    function openServerEmojis(cid, mid) {
        page.app.tap();
        page.client.loadEmojis(cid, function (list) {
            if (page.client.currentChannel !== cid) return;   // swiped away meanwhile
            if (list === null) { page.app.toast("Couldn't load this server's emoji."); return; }
            if (list.length === 0) { page.app.toast("This server has no emoji of its own."); return; }
            serverEmojiModel.clear();
            for (var i = 0; i < list.length; i++) {
                var e = list[i];
                serverEmojiModel.append({ name: e.label + (e.animated ? " (animated)" : ""), key: e.key });
            }
            serverEmojiDialog.cid = cid;
            serverEmojiDialog.mid = mid;
            serverEmojiDialog.selectedIndex = -1;
            serverEmojiDialog.open();
        });
    }

    ListModel { id: serverEmojiModel }

    SelectionDialog {
        id: serverEmojiDialog
        property string cid: ""
        property string mid: ""
        titleText: "Server emoji"
        model: serverEmojiModel
        onAccepted: {
            if (selectedIndex < 0 || selectedIndex >= serverEmojiModel.count) return;
            page.client.react(cid, mid, serverEmojiModel.get(selectedIndex).key, true);
            page.app.tap();
        }
    }

    // ---- forward: pick a DM or a channel of this server; Discord shows it as forwarded.
    ListModel { id: forwardModel }

    function openForward() {
        var cid = page.client.currentChannel;
        var list = page.client.forwardTargets(cid);
        if (list.length === 0) { page.app.toast("Nowhere to forward to yet."); return; }
        forwardModel.clear();
        for (var i = 0; i < list.length; i++)
            forwardModel.append({ name: String(list[i].name).replace(/</g, "\u2039"), cid: list[i].cid });
        forwardDialog.cid = cid;
        forwardDialog.mid = msgMenu.mid;
        forwardDialog.selectedIndex = -1;
        forwardDialog.open();
    }

    SelectionDialog {
        id: forwardDialog
        property string cid: ""
        property string mid: ""
        titleText: "Forward to"
        model: forwardModel
        onAccepted: {
            if (selectedIndex < 0 || selectedIndex >= forwardModel.count) return;
            var to = forwardModel.get(selectedIndex);
            var name = to.name;
            page.app.tap();
            page.client.forward(cid, mid, to.cid, function (ok) {
                if (ok) page.app.toast("Forwarded to " + name + ".");
            });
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

    function startReply(mid, author, body) {
        if (editMid !== "") endEdit();
        replyTo = mid;
        replyAuthor = author;
        replyText = body;
        composer.forceActiveFocus();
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

    // ---- voice messages: Voice (when the box is empty) records; Send or Cancel ends it.
    property bool canSend: (U.trim(composer.text) !== "" || (photo !== "" && editMid === "")) || editMid !== ""
    property string recordCid: ""
    property string recordReply: ""
    VoiceRecorder {
        id: recorder
        onFinished: {
            // Sent to the conversation it was recorded in, never one swiped to meanwhile.
            if (page.recordCid === "" || page.client.currentChannel !== page.recordCid) {
                page.app.toast("Not sent: you left the conversation it was recorded in.");
                return;
            }
            if (ms < 700) {
                page.app.toast("Too short: hold on a little longer.");
                return;
            }
            if (page.client.sendVoice(path, Math.round(ms / 1000), page.recordReply)) {
                if (page.replyTo === page.recordReply) { page.replyTo = ""; page.replyText = ""; }
                page.app.tap();
                page.jumpToEnd();
            }
        }
        onErrorChanged: if (error !== "") page.app.toast(error)
    }
    function startRecording() {
        if (recorder.recording) return;
        if (page.client.playingVoice !== "") page.client.stopVoice();
        recordCid = page.client.currentChannel;
        recordReply = replyTo;
        app.buzz();
        recorder.start();
    }
    Connections {
        target: page.client
        onChannelOpened: if (recorder.recording) recorder.cancel()
    }

    // ---- autocomplete: "@na" offers people who spoke here, "#ge" this server's channels,
    // ":fi" emoji names.
    ListModel { id: suggestModel }       // {label, fill}
    property int suggestStart: -1
    property variant emojiNames: []      // filled on first use from emoji.js

    // Who to offer for "@query": people in the loaded conversation, most recent first.
    // `people` is [{id, name}] newest speaker first; returns at most `max` of them.
    function rankPeople(people, query, max) {
        var starts = [], contains = [];
        for (var i = 0; i < people.length; i++) {
            var n = people[i].name.toLowerCase();
            if (n.indexOf(query) === 0) starts.push(people[i]);
            else if (query.length > 1 && n.indexOf(query) > 0) contains.push(people[i]);
        }
        return starts.concat(contains).slice(0, max);
    }

    // Which channels to offer for "#query". `channels` is [{id, name}] in the server's
    // own sidebar order; returns at most `max`. Default: names that start with the query,
    // then names that contain it (from two letters on), each kept in sidebar order.
    function rankChannels(channels, query, max) {
        var starts = [], contains = [];
        for (var i = 0; i < channels.length; i++) {
            var n = channels[i].name.toLowerCase();
            if (n.indexOf(query) === 0) starts.push(channels[i]);
            else if (query.length > 1 && n.indexOf(query) > 0) contains.push(channels[i]);
        }
        return starts.concat(contains).slice(0, max);
    }

    // Text channels of the open server, as the sidebar lists them. Empty in DMs:
    // channelModel then still holds the last server's channels, which can't be linked here.
    function serverChannels() {
        var out = [];
        if (client.currentChannelPrefix !== "#") return out;
        var model = client.channelModel;
        for (var i = 0; i < model.count; i++) {
            var c = model.get(i);
            if (c.prefix === "#" && /^\d{1,20}$/.test(c.cid)) out.push({ id: c.cid, name: c.name });
        }
        return out;
    }

    function recentPeople() {
        var seen = {}, out = [];
        var model = client.messageModel;
        for (var i = model.count - 1; i >= 0 && out.length < 40; i--) {
            var m = model.get(i);
            if (m.mine || m.isSystem || seen[m.authorId]) continue;
            seen[m.authorId] = true;
            out.push({ id: m.authorId, name: m.author });
        }
        return out;
    }

    function updateSuggestions() {
        suggestModel.clear();
        suggestStart = -1;
        if (!client || recorder.recording) return;
        var before = composer.text.substring(0, composer.cursorPosition);
        var m = /(^|\s)([@#:])([^\s@#:]{0,32})$/.exec(before);
        if (!m) return;
        var q = m[3].toLowerCase();
        var i;
        if (m[2] === "@") {
            var people = rankPeople(recentPeople(), q, 6);
            for (i = 0; i < people.length; i++) {
                var p = people[i];
                // @Name only resolves for one-word names; others get the raw mention.
                var insert = /\s/.test(p.name) && /^\d{1,20}$/.test(p.id) ? "<@" + p.id + "> "
                           : "@" + p.name.replace(/\s/g, "") + " ";
                suggestModel.append({ label: "@" + p.name, fill: insert });
            }
        } else if (m[2] === "#") {
            // Discord links a channel only by its raw <#id>; a typed "#name" stays plain text.
            var chans = rankChannels(serverChannels(), q, 6);
            for (i = 0; i < chans.length; i++)
                suggestModel.append({ label: "#" + chans[i].name, fill: "<#" + chans[i].id + "> " });
        } else {
            if (q.length < 2) return;
            if (emojiNames.length === 0) {
                var names = [], re = /:([^|:]+)\|/g, hit;
                while ((hit = re.exec(Emo.TABLE)) !== null) names.push(hit[1]);
                emojiNames = names;
            }
            var list = emojiNames;
            for (i = 0; i < list.length && suggestModel.count < 6; i++)
                if (list[i].toLowerCase().indexOf(q) === 0)
                    suggestModel.append({ label: ":" + list[i] + ":", fill: ":" + list[i] + ": " });
        }
        if (suggestModel.count > 0) suggestStart = before.length - m[3].length - 1;
    }

    function applySuggestion(insert) {
        if (suggestStart < 0) return;
        var t = composer.text, end = composer.cursorPosition, start = suggestStart;
        setComposerText(t.substring(0, start) + insert + t.substring(end));
        composer.cursorPosition = start + insert.length;
        suggestModel.clear();
        suggestStart = -1;
        app.tap();
    }

    // + next to the message box: what to attach.
    ContextMenu {
        id: attachMenu
        MenuLayout {
            MenuItem { text: "Photo"; onClicked: page.pickPhoto() }
            MenuItem { text: "GIF"; onClicked: page.pickGif() }
        }
    }

    function pickGif() {
        var picker = pageStack.push(Qt.resolvedUrl("GifPickerPage.qml"), app.pages({}));
        var cid = channelId, reply = replyTo;
        picker.picked.connect(function (url) {
            if (page.channelId !== cid || client.currentChannel !== cid) return;   // swiped away meanwhile
            if (client.send(url, reply)) {
                if (page.replyTo === reply) { page.replyTo = ""; page.replyText = ""; }
                page.jumpToEnd();
            }
        });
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
        showAt(i);
        return true;
    }

    function showAt(i) {
        focusIndex = i;
        list.positionViewAtIndex(i, ListView.Center);
        settle.restart();
    }

    // ---- replies that jump: tap "↳ name: text" to centre the original message,
    // loading older pages (40 messages each) until it turns up.
    property int replyJumpPages: 5      // at most this many pages; each costs a request and memory
    property string jumpMid: ""         // the original being looked for, else ""
    property int jumpPagesLeft: 0
    property variant jumpStarted: 0     // ms clock: variant, since real is a 32-bit float here

    function jumpToMessage(mid) {
        if (!client || mid === "") return;
        app.tap();
        var i = client.indexOfMid(mid);
        if (i >= 0) { jumpMid = ""; showAt(i); return; }
        if (!client.moreBefore) { app.toast("The original message was deleted."); return; }
        jumpMid = mid;
        jumpPagesLeft = replyJumpPages;
        jumpStarted = new Date().getTime();
        client.loadOlder();
    }

    // Called after each older-history request, also an empty page or an error. A search
    // that stalls anyway goes stale after 30 s, so a later scroll-up doesn't yank the view.
    function continueJump(ok) {
        if (jumpMid === "") return;
        if (new Date().getTime() - jumpStarted > 30000) { jumpMid = ""; return; }
        if (!ok) { jumpMid = ""; app.toast("Couldn't load older messages."); return; }
        var i = client.indexOfMid(jumpMid);
        if (i >= 0) { jumpMid = ""; showAt(i); return; }
        if (--jumpPagesLeft > 0 && client.moreBefore) { client.loadOlder(); return; }
        app.toast(client.moreBefore ? "The original message is too far back."
                                    : "The original message was deleted.");
        jumpMid = "";
    }

    function jumpToEnd() {
        jumpMid = "";                   // "Jump to latest" overrides a reply search still loading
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
        onOlderDone: page.continueJump(ok)
        onReloaded: if (!page.showFocus()) page.jumpToEnd()
        onChannelOpened: { page.jumpMid = ""; page.syncComposer(); }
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
    property int focusIndex: -1         // a message being shown (from Mentions or a reply), else -1

    Component.onCompleted: syncComposer()
    // Suggestions follow typing after a short pause: a list scan per key would lag.
    Timer { id: suggestTimer; interval: 150; onTriggered: page.updateSuggestions() }
    onStatusChanged: {
        if (status !== PageStatus.Active && recorder.recording) recorder.cancel();   // left the chat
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
                property int dots: 0
                // "is typing" with dots that cycle, like Discord's bouncing ones.
                Timer { interval: 400; repeat: true; running: parent.typing && Qt.application.active
                        onTriggered: parent.dots = (parent.dots + 1) % 4 }
                text: !page.client ? "" : typing ? page.client.typingText.replace(/\u2026$/, "") + ["", ".", "..", "..."][dots]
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

    // ---- swipe gestures, like Discord's app. Pull a message right-to-left: a short pull
    // replies to it, a much longer one edits it (your own messages only). Left-to-right goes
    // back. Distances are in contentX, which moves half as far as the finger in Qt 4's
    // overshoot: 40 is about 80 px of finger travel, 110 about 220 px of the 360 px screen.
    property int swipeReplyAt: 40
    property int swipeEditAt: 110
    property int swipeBackAt: 70
    property string swipeMid: ""        // the message the finger went down on, this touch only
    property bool swipeCanReply: false
    property bool swipeCanEdit: false
    property int swipeZone: 0           // 0 nothing, 1 reply, 2 edit, -1 back: for the hint and a tick
    property real swipeRowY: 0          // the touched row, in swiper coordinates (for the icon)
    property real swipeRowH: 0

    function swipeTouched(i, y, h) {
        swipeRowY = y;
        swipeRowH = h;
        var m = client ? client.messageModel.get(i) : null;
        swipeCanReply = canSwipe(m);
        swipeCanEdit = swipeCanReply && m.mine && m.raw !== "";
        swipeMid = swipeCanReply ? m.mid : "";
    }

    // A touch that ends without a swipe (a tap, a hold, a scroll) forgets its row, so a
    // later swipe that starts outside any message can't act on it.
    function swipeForget() {
        swipeMid = "";
        swipeCanReply = false;
        swipeCanEdit = false;
    }

    function canSwipe(m) {
        return !!m && m.sendState === "" && !m.isSystem && /^\d{1,20}$/.test(m.mid);
    }

    function zoneFor(p) {
        if (p <= -swipeBackAt) return -1;
        if (swipeCanEdit && p >= swipeEditAt) return 2;
        if (swipeCanReply && p >= swipeReplyAt) return 1;
        return 0;
    }

    function finishSwipe(p) {
        var zone = zoneFor(p);
        swipeZone = 0;
        if (zone === -1) { swipeForget(); saveDraft(); pageStack.pop(); return; }
        var mid = swipeMid;
        swipeForget();
        if (zone === 0 || !client || mid === "") return;
        // Look the message up again: a delete or a history page may have moved or removed it.
        var i = client.indexOfMid(mid);
        var m = i >= 0 ? client.messageModel.get(i) : null;
        if (!canSwipe(m)) return;
        if (zone === 2 && m.mine && m.raw !== "") startEdit(m.mid, m.raw);
        else startReply(m.mid, m.author, m.body);
    }

    // ---- messages (inside a horizontal rubber-band Flickable for the swipes above) ----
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
        // A tick each time the pull reaches a further zone, so reply and edit feel distinct.
        property real pull: 0
        onContentXChanged: {
            if (Math.abs(contentX) <= Math.abs(pull)) return;
            pull = contentX;
            var z = page.zoneFor(pull);
            if (z === page.swipeZone) return;
            page.swipeZone = z;
            if (z === 2) page.app.buzz();   // edit: a stronger buzz than reply's tick
            else page.app.tap();
        }
        onMovementEnded: {
            var p = pull;
            pull = 0;
            page.finishSwipe(p);
        }

        ListView {
            id: list
            // Right-to-left the list stays put and only the touched row slides (see the
            // delegate's slide); left-to-right the whole chat follows the finger, going back.
            x: Math.max(0, swiper.contentX)
            width: swiper.width
            height: swiper.height
            model: page.client ? page.client.messageModel : null
            cacheBuffer: 800
            boundsBehavior: Flickable.DragAndOvershootBounds
            delegate: MessageDelegate {
                client: page.client
                onLongPressed: page.openMenu(index)
                onReplyTapped: page.jumpToMessage(replyId)
                onTouched: page.swipeTouched(index, mapToItem(swiper, 0, 0).y, height)
                // Only the touched row reads contentX, so only it re-evaluates while swiping.
                // contentX moves half as far as the finger in the overshoot: x2 follows the finger.
                slide: page.swipeMid !== "" && mid === page.swipeMid ? Math.max(0, swiper.contentX) * 2 : 0
                onUntouched: page.swipeForget()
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
            onMovementStarted: page.swipeForget()      // a vertical scroll is not a swipe
            onContentYChanged: {
                page.updateAtBottom();
                if (contentY < 300 && movingVertically && page.client) page.client.loadOlder();
            }
            onContentHeightChanged: page.updateAtBottom()
        }
    }

    // Swipe hints that fade in as you pull sideways and say what letting go will do.
    Text {
        textFormat: Text.PlainText
        anchors.verticalCenter: swiper.verticalCenter
        x: 12
        opacity: Math.min(1, -swiper.contentX / page.swipeBackAt)
        visible: opacity > 0
        text: "‹ Back"
        color: page.swipeZone === -1 ? platformStyle.colorNormalLight : platformStyle.colorNormalMid
        font.pixelSize: T.fontSmall; font.bold: true
    }
    // In the gap the swiped row leaves: a round icon, like Discord's app. Dim until letting
    // go would do something, blurple with an arrow for Reply, light grey with a pencil for Edit.
    Item {
        id: swipeGap
        property real slide: Math.max(0, swiper.contentX) * 2
        visible: slide > 4 && page.swipeCanReply
        anchors.right: parent.right
        y: swiper.y + page.swipeRowY
        width: slide
        height: page.swipeRowH
        Rectangle {
            width: 48; height: 48; radius: 24
            // Centred in the gap, near the top of a tall message.
            x: Math.max(swipeGap.width - 56, (swipeGap.width - width) / 2)
            y: Math.min(swipeGap.height / 2, 40) - height / 2
            scale: Math.min(1, 0.4 + swipeGap.slide / (page.swipeReplyAt * 2) * 0.6)
            color: page.swipeZone === 2 ? T.swipeEdit : page.swipeZone === 1 ? T.accent : T.swipeIdle
            Image {
                anchors.centerIn: parent
                source: page.swipeZone === 2 ? "icons/edit.png" : "icons/reply.png"
                sourceSize.width: 32; sourceSize.height: 32
            }
        }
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

            // Autocomplete chips: tap one to complete the word being typed.
            Flickable {
                visible: suggestModel.count > 0
                width: parent.width
                height: visible ? 40 : 0
                contentWidth: chips.width
                flickableDirection: Flickable.HorizontalFlick
                clip: true
                Row {
                    id: chips
                    spacing: 6
                    Repeater {
                        model: suggestModel
                        Rectangle {
                            width: chipText.paintedWidth + 24; height: 36; radius: 18
                            color: chipMouse.pressed ? T.bgPressed : T.bgRaised
                            border.color: T.line
                            smooth: true
                            Text {
                                id: chipText
                                textFormat: Text.PlainText
                                anchors.centerIn: parent
                                text: label
                                color: platformStyle.colorNormalLight
                                font.pixelSize: T.fontSmall
                            }
                            MouseArea { id: chipMouse; anchors.fill: parent; onClicked: page.applySuggestion(fill) }
                        }
                    }
                }
            }

            Text {
                textFormat: Text.PlainText  // remote strings: never auto-detect rich text
                visible: page.client && page.client.rateNote !== ""
                width: parent.width
                text: page.client ? page.client.rateNote : ""
                color: T.orange; font.pixelSize: T.fontTiny
            }

            // While recording: a pulsing dot, the time, Cancel and Send.
            Item {
                visible: recorder.recording
                width: parent.width
                height: visible ? T.touch : 0
                Rectangle {
                    id: recDot
                    x: 14; anchors.verticalCenter: parent.verticalCenter
                    width: 14; height: 14; radius: 7
                    color: T.red
                    smooth: true
                    SequentialAnimation on opacity {
                        running: recorder.recording
                        loops: Animation.Infinite
                        NumberAnimation { to: 0.25; duration: 600; easing.type: Easing.InOutQuad }
                        NumberAnimation { to: 1; duration: 600; easing.type: Easing.InOutQuad }
                    }
                }
                Text {
                    textFormat: Text.PlainText
                    anchors.left: recDot.right; anchors.leftMargin: 10
                    anchors.verticalCenter: parent.verticalCenter
                    text: "Recording  " + U.duration(recorder.seconds)
                    color: platformStyle.colorNormalLight
                    font.pixelSize: T.fontNormal
                }
                Button {
                    id: recCancel
                    anchors.right: recSend.left; anchors.rightMargin: 6
                    anchors.verticalCenter: parent.verticalCenter
                    width: 86; height: T.touch
                    text: "Cancel"
                    onClicked: recorder.cancel()
                }
                Button {
                    id: recSend
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: 76; height: T.touch
                    text: "Send"
                    onClicked: recorder.stop()
                }
            }

            Item {
                visible: !recorder.recording
                width: parent.width
                height: visible ? Math.max(composer.height, sendBtn.height) : 0
                ToolButton {
                    id: attachBtn
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    visible: page.editMid === ""
                    width: visible ? T.touch : 0
                    iconSource: "toolbar-add"
                    flat: true
                    onClicked: attachMenu.open()
                }
                TextField {
                    id: composer
                    anchors.left: attachBtn.right
                    anchors.right: sendBtn.left; anchors.rightMargin: 6
                    anchors.verticalCenter: parent.verticalCenter
                    height: T.touch
                    placeholderText: "Message " + (page.client ? page.client.currentChannelPrefix + page.client.currentChannelName : "")
                    onTextChanged: {
                        if (!page.settingText && page.editMid === "" && text !== "" && page.client) page.client.composing();
                        suggestTimer.restart();
                    }
                    onCursorPositionChanged: suggestTimer.restart()
                    Keys.onReturnPressed: page.sendNow()
                    Keys.onEnterPressed: page.sendNow()
                }
                Button {
                    id: sendBtn
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: 76
                    height: T.touch
                    // An empty box offers a voice message instead, like Discord's apps.
                    text: page.editMid !== "" ? "Save" : page.canSend ? "Send" : "Voice"
                    enabled: !page.editBusy
                    onClicked: page.canSend ? page.sendNow() : page.startRecording()
                }
            }
        }
    }
}
