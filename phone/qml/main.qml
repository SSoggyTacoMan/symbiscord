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
        // Signed in (QR approved on the other phone): leave the login page.
        onSignedInChanged: if (client.signedIn && pageStack.currentPage
                               && pageStack.currentPage.objectName === "login") app.goHome()
    }

    // Optional QtMobility pieces, loaded so a missing module can't stop the app.
    Loader { id: haptics; source: "Haptics.qml" }
    Loader { id: sound; source: "Sound.qml" }

    InfoBanner { id: banner }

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
        if (sound.status === Loader.Ready) sound.item.ping();
        buzz();
        toast(author + " in #" + channelName + ": " + text);
    }

    function pages(extra) {
        var p = { client: client, app: app };
        for (var k in extra) p[k] = extra[k];
        return p;
    }
    function openSetup(firstRun) { pageStack.push(Qt.resolvedUrl("SetupPage.qml"), pages({ firstRun: firstRun })); }
    function openLogin() {
        if (pageStack.currentPage && pageStack.currentPage.objectName === "login") return;
        pageStack.clear();
        pageStack.push(Qt.resolvedUrl("LoginPage.qml"), pages({}), true);
    }
    function goHome() {
        pageStack.clear();
        pageStack.push(Qt.resolvedUrl("ServersPage.qml"), pages({}), true);
    }
    function openGuild(gid) {
        client.openGuild(gid);
        pageStack.push(Qt.resolvedUrl("ChannelsPage.qml"), pages({}));
    }
    function openChat(cid) {
        client.openChannel(cid);
        pageStack.push(Qt.resolvedUrl("ChatPage.qml"), pages({}));
    }

    Component.onCompleted: {
        client.loadSettings();
        if (!client.configured) {
            pageStack.push(Qt.resolvedUrl("SetupPage.qml"), pages({ firstRun: true }), true);
            return;
        }
        goHome();
        var last = client.lastChannel();
        if (last.channel !== "") {
            // Straight back into the last conversation; Back still walks up the stack.
            client.resume(last);
            pageStack.push(Qt.resolvedUrl("ChannelsPage.qml"), pages({}), true);
            pageStack.push(Qt.resolvedUrl("ChatPage.qml"), pages({}), true);
        }
        client.start();
    }
}
