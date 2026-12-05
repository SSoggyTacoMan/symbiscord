// Sign in to Discord by QR code. Relay mode: the relay talks to Discord; this page only
// shows the code the relay made and polls how it's going, and the token never reaches
// the phone. Direct mode: the same, answered by the in-app relay (DirectBackend.qml),
// which keeps the token on the phone; a typed token is the fallback there.
import QtQuick 1.1
import com.nokia.symbian 1.1
import "js/theme.js" as T

Page {
    id: page
    property variant client
    property variant app
    objectName: "login"
    orientationLock: PageOrientation.LockPortrait

    property string qrState: "starting"   // the relay's QR state: [preparing|]starting|qr|scanned|done|expired|cancelled|failed
    property bool direct: client ? client.direct : false
    property bool showToken: false
    property string tokenError: ""
    property int serial: 0
    property string scannedBy: ""
    property string error: ""
    property int expiresIn: 0
    property int autoRenewals: 0         // renew expired codes on our own a few times, then ask
    property bool signingIn: false       // token sign-in request in flight
    property bool tokenPending: false    // a typed token was accepted; Discord may still refuse it
    property bool gone: false

    Component.onDestruction: page.gone = true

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
            MenuItem { text: "New QR code"; onClicked: page.renew() }
            MenuItem { text: "Sign in with a token"; visible: page.direct; onClicked: { page.tokenError = ""; page.showToken = true; } }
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
            page.showToken = true;         // the form the user was using, with the reason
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
        showToken = false;                 // a fresh QR is now the active sign-in method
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

            // The code itself: black on white with a quiet zone, shown 1:1 (no scaling).
            Rectangle {
                anchors.horizontalCenter: parent.horizontalCenter
                width: 300; height: 300
                visible: !(page.direct && page.showToken)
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
                visible: !(page.direct && page.showToken)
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
                visible: page.qrState === "qr" && page.expiresIn > 0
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
                visible: (page.qrState === "expired" || page.qrState === "cancelled" || page.qrState === "failed")
                         && !(page.client && page.client.directBroken)
                text: "New QR code"
                onClicked: { page.autoRenewals = 0; page.renew(); }
            }
            Button {
                width: parent.width
                visible: page.direct && !page.showToken
                         && (page.qrState === "expired" || page.qrState === "cancelled" || page.qrState === "failed")
                         && !(page.client && page.client.directBroken)
                text: "Sign in with a token"
                onClicked: { page.tokenError = ""; page.showToken = true; tokenField.forceActiveFocus(); }
            }
            Button {
                width: parent.width
                visible: page.qrState === "failed"
                text: "Connection settings"
                onClicked: page.app.openSetup(false)
            }

            // Direct mode's fallback when the QR route fails (a captcha, no second phone).
            Column {
                visible: page.direct && page.showToken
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
                    onClicked: {
                        page.tokenError = "";
                        page.signingIn = true;
                        page.client.signInWithToken(tokenField.text, function (ok, why) {
                            if (page.gone) return;
                            page.signingIn = false;
                            if (ok) {
                                tokenField.text = "";
                                page.tokenPending = true;
                                page.qrState = "done";
                                page.client.start();
                            } else {
                                page.tokenError = why;
                            }
                        });
                    }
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
                Button {
                    width: parent.width
                    text: "Use a QR code instead"
                    enabled: !page.signingIn
                    onClicked: { page.autoRenewals = 0; page.renew(); }
                }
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
                      + "In direct mode your token is stored on this phone; Sign out removes it and signs it out at Discord.\n\n"
                      + "No other phone to scan with? Options, Sign in with a token."
                    : "This signs in as your own account, which breaks Discord's rules: the account can be banned. "
                      + "Your token stays on your relay and is never stored on this phone.\n\n"
                      + "No other phone to scan with? On the server run:  symrelay --set-token"
            }
        }
    }
}
