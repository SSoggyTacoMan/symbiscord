// Symbiscord: a Discord client for Symbian Belle, talking to its own relay or, in
// direct mode, to Discord itself.
import QtQuick 1.1
import com.nokia.symbian 1.1
import com.nokia.extras 1.1

PageStackWindow {
    id: app
    showStatusBar: true      // native Belle status bar + pull-down notification shade
    showToolBar: true        // native bottom toolbar (Back / Options), no hamburger
    platformInverted: false  // dark

    Client {
        id: client
        onPing: app.mentioned(author, text, channelName, channelId)
        onNotice: app.toast(text)
        onSignInNeeded: app.openLogin()
        onChannelGone: app.channelGone()
        // Signed in (QR approved on the other phone): leave the login page.
        onSignedInChanged: if (client.signedIn && pageStack.currentPage
                               && pageStack.currentPage.objectName === "login") app.goHome()
    }

    // Optional QtMobility pieces, loaded so a missing module can't stop the app.
    Loader { id: haptics; source: "Haptics.qml" }
    Loader { id: sound; source: "Sound.qml" }
    Loader { id: profile; source: "Profile.qml" }

    InfoBanner { id: banner }

    // One sign-out dialog for every page: the action means the same thing everywhere.
    QueryDialog {
        id: signOutDialog
        titleText: "Sign out?"
        message: client.direct
                 ? "This phone forgets your Discord token and Discord signs it out. To use Symbiscord again you sign in again."
                 : "The relay forgets your Discord token. To use Symbiscord again you scan a new QR code."
        acceptButtonText: "Sign out"
        rejectButtonText: "Cancel"
        onAccepted: client.signOut(function (ok) {
            if (!ok) app.toast("Couldn't sign out. Try again.");
        })
    }

    // Long-press on a DM, server or channel row: mute or unmute it on this phone.
    ContextMenu {
        id: muteMenu
        property string target: ""
        property bool muted: false
        MenuLayout {
            MenuItem {
                text: muteMenu.muted ? "Unmute notifications" : "Mute notifications"
                onClicked: app.toggleMute(muteMenu.target)
            }
        }
    }

    // A background pop-up was tapped: come forward on that conversation.
    Connections {
        target: native
        onNotificationTapped: app.openFromPopup(tag)
    }

    // QML 1 has no clipboard API, but TextEdit can copy its own selection.
    TextEdit { id: clip; visible: false }

    function tap() { if (haptics.status === Loader.Ready) haptics.item.tap(); }
    function buzz() { if (haptics.status === Loader.Ready) haptics.item.buzz(); }
    // Remote text (names, message snippets) must never be parsed as markup.
    function toast(t) { banner.text = String(t).replace(/</g, "\u2039"); banner.open(); }
    function copy(t) {
        clip.text = t;
        clip.selectAll();
        clip.copy();
        toast("Copied");
    }

    function mentioned(author, text, channelName, channelId) {
        var page = pageStack.currentPage;
        var looking = Qt.application.active && page && page.objectName === "chat" &&
                      channelId === client.currentChannel && client.viewerAtBottom;
        if (looking) {
            tap();                                   // already reading it: a subtle nudge
            return;
        }
        // The tone follows the phone's profile (none on Silent), like Messaging does.
        var toneOk = profile.status !== Loader.Ready || profile.item.toneAllowed();
        if (toneOk && sound.status === Loader.Ready) sound.item.ping();
        buzz();
        channelName = String(channelName || "");
        var where = "";
        if (channelName.charAt(0) === "#") where = " in " + channelName;
        else if (channelName !== "" && channelName !== author) where = " in " + channelName;
        if (Qt.application.active) {
            toast(author + where + ": " + text);
        } else {
            // In the background the in-app banner can't be seen: ask the system instead.
            native.systemNotify(author + where, text, channelId);
        }
    }

    // Back on the home screen. Symbian's own Messaging doesn't close there: it goes
    // behind other apps and keeps receiving, and Options -> Exit really quits.
    // DECISION (owner): return "hide" to work like Messaging, or "quit" to close the
    // app like before (then pings stop until you open it again).
    function backAtHome() {
        return "hide";
    }
    function leaveHome() {
        if (backAtHome() === "quit") Qt.quit();
        else native.sendToBackground();
    }

    function openFromPopup(cid) {
        native.bringToForeground();
        var page = pageStack.currentPage;
        if (!page || !client.signedIn || cid === "") return;
        // Not while signing in or setting up: those pages own the whole screen.
        if (page.objectName === "login" || page.objectName === "setup") return;
        if (page.objectName === "chat" && client.currentChannel === cid) return;
        // Unknown channel (deleted, access lost, not loaded): leave the pages as they are.
        if (!client.hasChannel(cid)) {
            toast("That conversation isn't available.");
            return;
        }
        // Like opening it from Mentions: Home underneath, the chat on top, so Back
        // walks up the way it always does.
        while (pageStack.depth > 1) pageStack.pop(undefined, true);
        openChat(cid);
    }

    function muteMenuFor(id) {
        muteMenu.target = id;
        muteMenu.muted = client.isMuted(id);
        muteMenu.open();
    }
    function toggleMute(id) {
        if (!id) return;
        var on = !client.isMuted(id);
        client.setMuted(id, on);
        toast(on ? "Muted on this phone: no sound or pop-ups." : "Unmuted.");
    }

    function pages(extra) {
        var p = { client: client, app: app };
        for (var k in extra) p[k] = extra[k];
        return p;
    }
    function openSetup(firstRun) { pageStack.push(Qt.resolvedUrl("SetupPage.qml"), pages({ firstRun: firstRun })); }
    function confirmSignOut() { signOutDialog.open(); }
    function channelGone() {
        // The open conversation disappeared (deleted or access lost): go up a level.
        var page = pageStack.currentPage;
        if (!page || (page.objectName !== "chat" && page.objectName !== "pins")) return;
        if (page.objectName === "pins") pageStack.pop(undefined, true);
        if (pageStack.currentPage && pageStack.currentPage.objectName === "chat") pageStack.pop();
        toast("That channel is no longer available.");
    }
    function openLogin() {
        signOutDialog.close();
        if (pageStack.currentPage && pageStack.currentPage.objectName === "login") return;
        pageStack.clear();
        pageStack.push(Qt.resolvedUrl("LoginPage.qml"), pages({}), true);
    }
    function goHome(initialTab) {
        signOutDialog.close();
        pageStack.clear();
        pageStack.push(Qt.resolvedUrl("HomePage.qml"), pages({ initialTab: initialTab || "" }), true);
    }
    function openGuild(gid) {
        client.openGuild(gid);
        pageStack.push(Qt.resolvedUrl("ChannelsPage.qml"), pages({}));
    }
    function openPins() {
        if (client.currentChannel === "") return;
        client.loadPins(client.currentChannel);
        pageStack.push(Qt.resolvedUrl("PinsPage.qml"), pages({}));
    }
    function openChat(cid, mid) {
        // Re-opening the channel that is already current (after Back) reloads it:
        // it may have failed to load, or be stale.
        client.focusMid = mid || "";      // a ping from Mentions: show that message
        client.openChannel(cid, cid === client.currentChannel);
        pageStack.push(Qt.resolvedUrl("ChatPage.qml"), pages({}));
    }

    Component.onCompleted: {
        client.loadSettings();
        if (!client.configured) {
            pageStack.push(Qt.resolvedUrl("SetupPage.qml"), pages({ firstRun: true }), true);
            return;
        }
        var last = client.lastChannel();
        goHome(last.channel !== "" && last.guild === client.dmGuild ? "dms" : "");
        if (last.channel !== "") {
            // Straight back into the last conversation; Back still walks up the stack.
            client.resume(last);
            // A DM goes back to the DMs tab; a server channel to its channel list.
            if (last.guild !== client.dmGuild)
                pageStack.push(Qt.resolvedUrl("ChannelsPage.qml"), pages({}), true);
            pageStack.push(Qt.resolvedUrl("ChatPage.qml"), pages({}), true);
        }
        client.start();
    }
}
