// Onboarding and connection settings: relay mode (address + key, tested live before
// saving) or direct mode (no relay; the phone signs in to Discord itself).
import QtQuick 1.1
import com.nokia.symbian 1.1
import "js/theme.js" as T

Page {
    id: page
    property variant client
    property variant app
    property bool firstRun: true
    property bool busy: false
    property bool okResult: false
    property string result: ""
    property string choice: client && client.direct ? "direct" : "relay"
    property bool modeChanged: false
    property bool gone: false

    orientationLock: PageOrientation.LockPortrait
    Component.onDestruction: page.gone = true

    // Start using the saved settings right away: the page may be popped during the
    // short "Connected…" pause, and a deferred reconnect would be lost with it.
    function connectNow() {
        page.client.bootstrapped = false;
        page.client.everOnline = false;
        page.client.start();
    }

    tools: ToolBarLayout {
        ToolButton {
            iconSource: "toolbar-back"
            onClicked: {
                if (page.firstRun) Qt.quit();
                else if (page.modeChanged) page.app.goHome();  // stale pages belong to the old mode
                else pageStack.pop();
            }
        }
    }

    Rectangle { anchors.fill: parent; color: T.bgChat }

    Flickable {
        anchors.fill: parent
        contentHeight: form.height + 40
        flickableDirection: Flickable.VerticalFlick

        Column {
            id: form
            x: 20; y: 24
            width: parent.width - 40
            spacing: 14

            Text {
                textFormat: Text.PlainText  // remote strings: never auto-detect rich text
                text: "Symbiscord"
                color: platformStyle.colorNormalLight
                font.pixelSize: 30
                font.bold: true
            }
            Text { textFormat: Text.PlainText; text: "Connect through"; color: platformStyle.colorNormalLight; font.pixelSize: T.fontSmall; font.bold: true }
            ButtonRow {
                width: parent.width
                Button {
                    text: "Relay"
                    height: T.touch
                    enabled: !page.busy
                    checked: page.choice === "relay"
                    onClicked: { page.choice = "relay"; page.result = ""; }
                }
                Button {
                    text: "Direct"
                    height: T.touch
                    enabled: !page.busy
                    checked: page.choice === "direct"
                    onClicked: { page.choice = "direct"; page.result = ""; }
                }
            }

            // ---- direct mode
            Text {
                textFormat: Text.PlainText
                visible: page.choice === "direct"
                width: parent.width
                wrapMode: Text.Wrap
                color: platformStyle.colorNormalMid
                font.pixelSize: T.fontSmall
                text: "This phone talks to Discord itself: no relay or server needed. It needs a firmware with TLS 1.2, such as Reborn. You sign in on the next screen."
            }
            Text {
                textFormat: Text.PlainText
                visible: page.choice === "direct"
                width: parent.width
                wrapMode: Text.Wrap
                color: T.red
                font.pixelSize: T.fontSmall
                text: "This signs in as your own account, which breaks Discord's rules: the account can be banned. In direct mode your sign-in token is stored on this phone."
            }
            Button {
                visible: page.choice === "direct"
                width: parent.width
                height: T.touch
                enabled: !page.busy
                text: page.client && page.client.direct ? "Keep direct mode" : "Use direct mode"
                onClicked: {
                    page.busy = true;
                    page.modeChanged = page.modeChanged || !page.client.direct;
                    page.client.setMode("direct");
                    page.connectNow();
                    if (page.firstRun || page.modeChanged) page.app.goHome();
                    else saveTimer.start();
                }
            }

            // ---- relay mode
            Text {
                textFormat: Text.PlainText  // remote strings: never auto-detect rich text
                visible: page.choice === "relay"
                width: parent.width
                wrapMode: Text.Wrap
                color: platformStyle.colorNormalMid
                font.pixelSize: T.fontSmall
                text: "Enter your relay's address and key, for example https://1.2.3.4:8443. The first connection remembers the relay's certificate; after that, only that relay is trusted."
            }

            Text { visible: page.choice === "relay"; textFormat: Text.PlainText; text: "Relay address"; color: platformStyle.colorNormalLight; font.pixelSize: T.fontSmall; font.bold: true }
            TextField {
                id: urlField
                visible: page.choice === "relay"
                width: parent.width
                text: page.client && page.client.relayUrl !== "" ? page.client.relayUrl : "https://"
                placeholderText: "https://1.2.3.4:8443"
                inputMethodHints: Qt.ImhUrlCharactersOnly | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
            }

            Text { visible: page.choice === "relay"; textFormat: Text.PlainText; text: "Relay key"; color: platformStyle.colorNormalLight; font.pixelSize: T.fontSmall; font.bold: true }
            TextField {
                id: keyField
                visible: page.choice === "relay"
                width: parent.width
                text: page.client ? page.client.relayKey : ""
                placeholderText: "RELAY_KEY from the relay's .env"
                echoMode: TextInput.PasswordEchoOnEdit
                inputMethodHints: Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
            }

            Button {
                visible: page.choice === "relay"
                width: parent.width
                height: T.touch
                text: page.busy ? "Checking…" : "Connect"
                enabled: !page.busy
                onClicked: {
                    page.busy = true;
                    page.result = "";
                    page.client.testRelay(urlField.text, keyField.text, function (ok, msg) {
                        if (page.gone || page.status !== PageStatus.Active) return;
                        page.busy = false;
                        page.okResult = ok;
                        page.result = msg;
                        if (ok) {
                            page.modeChanged = page.modeChanged || page.client.direct;
                            page.client.setMode("relay");
                            page.client.saveRelay(urlField.text, keyField.text);
                            page.busy = true;          // no second test during the pause
                            page.connectNow();
                            if (page.firstRun || page.modeChanged) page.app.goHome();
                            else saveTimer.start();
                        }
                    });
                }
            }

            Text {
                textFormat: Text.PlainText  // remote strings: never auto-detect rich text
                width: parent.width
                visible: page.result !== ""
                wrapMode: Text.Wrap
                text: page.result
                color: page.okResult ? T.green : T.red
                font.pixelSize: T.fontSmall
            }
        }
    }

    // Let the user read "Connected as ..." for a moment before moving on.
    Timer {
        id: saveTimer
        interval: 700
        onTriggered: {
            // connectNow() already started the new connection.
            if (page.firstRun || page.modeChanged) page.app.goHome();
            else pageStack.pop();
        }
    }
}
