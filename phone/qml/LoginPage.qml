// Sign in to Discord, three ways (tabs at the top):
//  * QR code, scanned with the Discord app on another phone (Discord's remote auth).
//  * Token typed or pasted on this phone.
//  * From a computer, like Discord's Wear OS app: this phone serves a one-field page on
//    the WLAN (native/pairserver.cpp); the token pasted there comes back here.
// Relay mode: the relay talks to Discord and keeps the token; a typed token passes
// through to it once and is not kept on the phone. Direct mode: answered by the in-app
// relay (DirectBackend.qml), which keeps the token on the phone.
import QtQuick 1.1
import com.nokia.symbian 1.1
import Symbiscord 1.0
import "js/theme.js" as T

Page {
    id: page
    property variant client
    property variant app
    objectName: "login"
    orientationLock: PageOrientation.LockPortrait

    property string qrState: "starting"   // the relay's QR state: [preparing|]starting|qr|scanned|done|expired|cancelled|failed
    property bool direct: client ? client.direct : false
    property string method: "qr"         // qr | token | pc
    property bool showToken: method !== "qr"   // a typed token (here or from a computer) is the active sign-in
    property string tokenError: ""
    property int serial: 0
    property string scannedBy: ""
    property string error: ""
    property int expiresIn: 0
    property int autoRenewals: 0         // renew expired codes on our own a few times, then ask
    property bool signingIn: false       // token sign-in request in flight
    property bool tokenPending: false    // a typed token was accepted; Discord may still refuse it
    property bool gone: false

    Component.onDestruction: { page.gone = true; pair.stop(); }

    PairServer {
        id: pair
        onTokenReceived: page.useToken(token)
    }

    function pick(m) {
        if (page.signingIn) return;
        page.tokenError = "";
        page.method = m;
        if (m === "pc") pair.start(); else pair.stop();
        if (m === "qr") { page.autoRenewals = 0; page.renew(); }
        if (m === "token") tokenField.forceActiveFocus();
    }

    // A token from the field or from the computer page. cb-free: the page shows the outcome.
    function useToken(tk) {
        if (page.signingIn || page.gone) return;
        page.tokenError = "";
        page.signingIn = true;
        page.client.signInWithToken(tk, function (ok, why) {
            if (page.gone) return;
            page.signingIn = false;
            if (ok) {
                tokenField.text = "";
                pair.stop();
                page.tokenPending = true;
                page.qrState = "done";
                page.client.start();
            } else {
                page.tokenError = why;
                if (page.method === "pc") pair.start();   // a fresh page for another try
            }
        });
    }

    // A sign-in that ends without an account (Discord refused the token) asks for the
    // login page again. We may still be on it with the poll stopped at "done": pick the
    // status back up so the reason shows.
    Connections {
        target: page.client
        onSignInNeeded: if (page.qrState === "done") page.poll()
    }

    tools: ToolBarLayout {
        ToolButton { iconSource: "toolbar-back"; onClicked: Qt.quit() }
        ToolButton { iconSource: "toolbar-menu"; onClicked: menu.open() }
    }

    Menu {
        id: menu
        content: MenuLayout {
            MenuItem { text: "New QR code"; onClicked: page.pick("qr") }
            MenuItem { text: "Sign in with a token"; onClicked: page.pick("token") }
            MenuItem { text: "Sign in from a computer"; onClicked: page.pick("pc") }
            MenuItem { text: "Connection settings"; onClicked: page.app.openSetup(false) }
            MenuItem { text: "Exit"; onClicked: Qt.quit() }
        }
    }

    function apply(d) {
        if (!d || page.gone) return;
        if (d.signed_in) {                 // done: the relay switches over and says "tree"
            qrState = "done";
            client.start();
            return;
        }
        var q = d.qr;
        qrState = q.state;
        serial = q.serial;
        scannedBy = q.user || "";
        error = q.error || "";
        expiresIn = q.expires_in || 0;
        if (page.tokenPending && qrState === "failed") {
            page.tokenPending = false;
            if (page.method === "qr") page.method = "token";   // the form the user was using, with the reason
            else if (page.method === "pc") pair.start();       // a fresh page for another try
            page.tokenError = error !== "" ? error : "Discord refused that token.";
            return;
        }
        if (qrState === "idle" && !page.showToken) renew();
        else if (qrState === "expired" && autoRenewals < 4 && !page.showToken && status === PageStatus.Active) {
            autoRenewals++;
            renew();
        }
    }

    function renew() {
        if (page.client && page.client.directBroken) {
            qrState = "failed";
            error = "Direct mode didn't start: this build's in-app relay failed to load. Use relay mode in Connection settings.";
            return;
        }
        method = "qr";                     // a fresh QR is now the active sign-in method
        pair.stop();
        tokenPending = false;
        qrState = "starting";
        client.startQr(apply);
    }

    function poll() {
        client.loginStatus(function (st, d) {
            if (st !== 200) {
                if (page.showToken) return;   // the token form reports its own failure
                page.qrState = "failed";
                page.error = page.client.directBroken
                    ? "Direct mode didn't start: this build's in-app relay failed to load. Use relay mode in Connection settings."
                    : st === 0
                    ? (page.client.direct ? "Can't reach Discord." : "Can't reach the relay.")
                    : st === 401 ? "The relay rejected the key." : "The relay answered with an error (" + st + ").";
                return;
            }
            page.apply(d);
        });
    }

    onStatusChanged: {
        if (status !== PageStatus.Active) return;
        autoRenewals = 0;
        if (client && client.directBroken) {
            qrState = "failed";
            error = "Direct mode didn't start: this build's in-app relay failed to load. Use relay mode in Connection settings.";
            return;
        }
        // Signed in while another page was on top (e.g. Connection settings): leave.
        if (client && client.signedIn) {
            qrState = "done";
            app.goHome();
            return;
        }
        poll();
    }

    Timer {
        interval: 2000
        repeat: true
        running: page.status === PageStatus.Active && page.qrState !== "done"
                 && !(page.client && page.client.directBroken) && Qt.application.active
        onTriggered: page.poll()
    }

    Rectangle { anchors.fill: parent; color: T.bgChat }

    PageHeader { id: header; title: "Sign in to Discord"; client: page.client }

    Flickable {
        anchors.top: header.bottom
        anchors.bottom: parent.bottom
        width: parent.width
        contentHeight: col.height + 32
        flickableDirection: Flickable.VerticalFlick
        clip: true

        Column {
            id: col
            x: platformStyle.paddingLarge; y: platformStyle.paddingLarge
            width: parent.width - 2 * platformStyle.paddingLarge
            spacing: platformStyle.paddingLarge

            ButtonRow {
                width: parent.width
                Button { text: "QR code"; height: T.touch; checked: page.method === "qr"; enabled: !page.signingIn; onClicked: page.pick("qr") }
                Button { text: "Token"; height: T.touch; checked: page.method === "token"; enabled: !page.signingIn; onClicked: page.pick("token") }
                Button { text: "Computer"; height: T.touch; checked: page.method === "pc"; enabled: !page.signingIn; onClicked: page.pick("pc") }
            }

            // The code itself: black on white with a quiet zone, shown 1:1 (no scaling).
            Rectangle {
                anchors.horizontalCenter: parent.horizontalCenter
                width: 300; height: 300
                visible: page.method === "qr"
                         && page.qrState !== "failed" && page.qrState !== "expired" && page.qrState !== "cancelled"
                color: page.qrState === "qr" ? "white" : T.bgRaised
                Image {
                    id: qr
                    anchors.centerIn: parent
                    visible: page.qrState === "qr"
                    source: page.qrState === "qr" ? page.client.qrUrl(page.serial) : ""
                    smooth: false
                    asynchronous: true
                }
                BusyIndicator {
                    anchors.centerIn: parent
                    width: 48; height: 48
                    running: visible
                    visible: page.qrState === "preparing" || page.qrState === "starting" || page.qrState === "done"
                             || (page.qrState === "qr" && qr.status !== Image.Ready)
                }
                Text {
                    textFormat: Text.PlainText  // remote strings: never auto-detect rich text
                    visible: page.qrState === "scanned"
                    anchors.centerIn: parent
                    width: parent.width - 40
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                    text: "Scanned by " + page.scannedBy + ".\nTap Log in on that phone."
                    color: platformStyle.colorNormalLight
                    font.pixelSize: platformStyle.fontSizeLarge
                }
            }

            Text {
                textFormat: Text.PlainText  // remote strings: never auto-detect rich text
                visible: page.method === "qr" || page.qrState === "done"
                width: parent.width
                wrapMode: Text.Wrap
                color: page.qrState === "failed" ? T.red : platformStyle.colorNormalLight
                font.pixelSize: platformStyle.fontSizeMedium
                text: page.qrState === "qr" ? "Open Discord on your other phone, tap your avatar, then Settings, Scan QR Code, and point it here."
                    : page.qrState === "scanned" ? "Almost there."
                    : page.qrState === "done" ? "Signed in. Loading your servers…"
                    : page.qrState === "expired" ? "That code expired."
                    : page.qrState === "cancelled" ? "Sign-in was cancelled on the other phone."
                    : page.qrState === "failed" ? page.error
                    : page.qrState === "preparing" ? "Making a sign-in key on this phone. The first time this takes up to a minute…"
                    : "Getting a code from Discord…"
            }
            Text {
                textFormat: Text.PlainText
                visible: page.method === "qr" && page.qrState === "qr" && page.expiresIn > 0
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                text: "Code expires in " + (page.expiresIn >= 60
                        ? Math.floor(page.expiresIn / 60) + ":" + (page.expiresIn % 60 < 10 ? "0" : "") + (page.expiresIn % 60)
                        : page.expiresIn + " s")
                color: platformStyle.colorNormalMid
                font.pixelSize: platformStyle.fontSizeSmall
            }

            Button {
                width: parent.width
                visible: page.method === "qr"
                         && (page.qrState === "expired" || page.qrState === "cancelled" || page.qrState === "failed")
                         && !(page.client && page.client.directBroken)
                text: "New QR code"
                onClicked: page.pick("qr")
            }
            Button {
                width: parent.width
                visible: page.method === "qr" && page.qrState === "failed"
                text: "Connection settings"
                onClicked: page.app.openSetup(false)
            }

            // A token typed or pasted on this phone.
            Column {
                visible: page.method === "token" && page.qrState !== "done"
                width: parent.width
                spacing: platformStyle.paddingMedium
                TextField {
                    id: tokenField
                    width: parent.width
                    placeholderText: "Discord token"
                    echoMode: TextInput.PasswordEchoOnEdit
                    enabled: !page.signingIn
                    inputMethodHints: Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
                }
                Button {
                    width: parent.width
                    height: T.touch
                    text: page.signingIn ? "Signing in…" : "Sign in"
                    enabled: !page.signingIn && tokenField.text !== ""
                    onClicked: page.useToken(tokenField.text)
                }
                Text {
                    textFormat: Text.PlainText
                    visible: page.tokenError !== ""
                    width: parent.width
                    wrapMode: Text.Wrap
                    color: T.red
                    font.pixelSize: platformStyle.fontSizeSmall
                    text: page.tokenError
                }
            }

            // From a computer (or another phone) on the same WLAN.
            Column {
                visible: page.method === "pc" && page.qrState !== "done"
                width: parent.width
                spacing: platformStyle.paddingMedium
                Text {
                    textFormat: Text.PlainText
                    width: parent.width
                    wrapMode: Text.Wrap
                    color: platformStyle.colorNormalLight
                    font.pixelSize: platformStyle.fontSizeMedium
                    text: pair.running ? "On a computer on the same WLAN, open:"
                          : page.signingIn ? "Got it. Signing in…" : pair.error   // the page closes after one token
                }
                Rectangle {
                    visible: pair.running
                    width: parent.width
                    height: pairUrl.height + 24
                    radius: 6
                    color: T.bgRaised
                    Text {
                        id: pairUrl
                        textFormat: Text.PlainText
                        anchors.centerIn: parent
                        width: parent.width - 16
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WrapAnywhere
                        text: pair.url
                        color: "white"
                        font.pixelSize: platformStyle.fontSizeLarge
                        font.bold: true
                    }
                }
                Text {
                    textFormat: Text.PlainText
                    visible: pair.running
                    width: parent.width
                    wrapMode: Text.Wrap
                    color: platformStyle.colorNormalMid
                    font.pixelSize: platformStyle.fontSizeSmall
                    text: "Paste your Discord token there and press Send. Keep this screen open. The page closes after 10 minutes."
                          + " Only on your own WLAN: the token crosses it unencrypted."
                }
                BusyIndicator { anchors.horizontalCenter: parent.horizontalCenter; running: visible; visible: page.signingIn }
                Button {
                    width: parent.width
                    visible: !pair.running && !page.signingIn
                    text: "Open the page again"
                    onClicked: page.pick("pc")
                }
            }
            Text {
                textFormat: Text.PlainText
                visible: page.method === "pc" && page.tokenError !== ""
                width: parent.width
                wrapMode: Text.Wrap
                color: T.red
                font.pixelSize: platformStyle.fontSizeSmall
                text: page.tokenError
            }

            Rectangle { width: parent.width; height: 1; color: T.line }

            Text {
                textFormat: Text.PlainText
                width: parent.width
                wrapMode: Text.Wrap
                color: platformStyle.colorNormalMid
                font.pixelSize: platformStyle.fontSizeSmall
                text: page.direct
                    ? "This signs in as your own account, which breaks Discord's rules: the account can be banned. "
                      + "In direct mode your token is stored on this phone; Sign out removes it and signs it out at Discord."
                    : "This signs in as your own account, which breaks Discord's rules: the account can be banned. "
                      + "Your token is kept on your relay, never on this phone. A token you type here is sent to the relay once.\n\n"
                      + "No QR scanner, keyboard or computer at hand? On the server run:  symrelay --set-token"
            }
        }
    }
}
