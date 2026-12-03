// Sign in to Discord by QR code. The relay talks to Discord; this page only shows the
// code the relay made and polls how it's going. Your token never reaches the phone.
import QtQuick 1.1
import com.nokia.symbian 1.1
import "js/theme.js" as T

Page {
    id: page
    property variant client
    property variant app
    objectName: "login"
    orientationLock: PageOrientation.LockPortrait

    property string qrState: "starting"   // the relay's QR state: starting|qr|scanned|done|expired|cancelled|failed
    property int serial: 0
    property string scannedBy: ""
    property string error: ""
    property int expiresIn: 0
    property int autoRenewals: 0         // renew expired codes on our own a few times, then ask

    tools: ToolBarLayout {
        ToolButton { iconSource: "toolbar-back"; onClicked: Qt.quit() }
        ToolButton { iconSource: "toolbar-menu"; onClicked: menu.open() }
    }

    Menu {
        id: menu
        content: MenuLayout {
            MenuItem { text: "New QR code"; onClicked: page.renew() }
            MenuItem { text: "Relay settings"; onClicked: page.app.openSetup(false) }
            MenuItem { text: "Exit"; onClicked: Qt.quit() }
        }
    }

    function apply(d) {
        if (!d) return;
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
        if (qrState === "idle") renew();
        else if (qrState === "expired" && autoRenewals < 4 && status === PageStatus.Active) {
            autoRenewals++;
            renew();
        }
    }

    function renew() {
        qrState = "starting";
        client.startQr(apply);
    }

    function poll() { client.loginStatus(apply); }

    onStatusChanged: if (status === PageStatus.Active) { autoRenewals = 0; poll(); }

    Timer {
        interval: 2000
        repeat: true
        running: page.status === PageStatus.Active && page.qrState !== "done" && Qt.application.active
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
                    visible: page.qrState === "starting" || page.qrState === "done" || (page.qrState === "qr" && qr.status !== Image.Ready)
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
                    : "Getting a code from Discord…"
            }

            Button {
                width: parent.width
                visible: page.qrState === "expired" || page.qrState === "cancelled" || page.qrState === "failed"
                text: "New QR code"
                onClicked: { page.autoRenewals = 0; page.renew(); }
            }

            Rectangle { width: parent.width; height: 1; color: T.line }

            Text {
                textFormat: Text.PlainText
                width: parent.width
                wrapMode: Text.Wrap
                color: platformStyle.colorNormalMid
                font.pixelSize: platformStyle.fontSizeSmall
                text: "This signs in as your own account, which breaks Discord's rules: the account can be banned. "
                    + "Your token stays on your relay and is never stored on this phone.\n\n"
                    + "No other phone to scan with? On the server run:  symrelay --set-token"
            }
        }
    }
}
