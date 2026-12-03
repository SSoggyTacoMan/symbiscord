// Onboarding: relay address + key, tested live before saving. Shown once.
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

    orientationLock: PageOrientation.LockPortrait

    tools: ToolBarLayout {
        ToolButton {
            iconSource: "toolbar-back"
            onClicked: page.firstRun ? Qt.quit() : pageStack.pop()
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
            Text {
                textFormat: Text.PlainText  // remote strings: never auto-detect rich text
                width: parent.width
                wrapMode: Text.Wrap
                color: platformStyle.colorNormalMid
                font.pixelSize: T.fontSmall
                text: "Enter your relay's address and key, for example https://1.2.3.4:8443. The first connection remembers the relay's certificate; after that, only that relay is trusted."
            }

            Text { textFormat: Text.PlainText; text: "Relay address"; color: platformStyle.colorNormalLight; font.pixelSize: T.fontSmall; font.bold: true }
            TextField {
                id: urlField
                width: parent.width
                text: page.client && page.client.relayUrl !== "" ? page.client.relayUrl : "https://"
                placeholderText: "https://1.2.3.4:8443"
                inputMethodHints: Qt.ImhUrlCharactersOnly | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
            }

            Text { textFormat: Text.PlainText; text: "Relay key"; color: platformStyle.colorNormalLight; font.pixelSize: T.fontSmall; font.bold: true }
            TextField {
                id: keyField
                width: parent.width
                text: page.client ? page.client.relayKey : ""
                placeholderText: "RELAY_KEY from the relay's .env"
                echoMode: TextInput.PasswordEchoOnEdit
                inputMethodHints: Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
            }

            Button {
                width: parent.width
                height: T.touch
                text: page.busy ? "Checking…" : "Connect"
                enabled: !page.busy
                onClicked: {
                    page.busy = true;
                    page.result = "";
                    page.client.testRelay(urlField.text, keyField.text, function (ok, msg) {
                        page.busy = false;
                        page.okResult = ok;
                        page.result = msg;
                        if (ok) {
                            page.client.saveRelay(urlField.text, keyField.text);
                            saveTimer.start();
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
            if (page.firstRun) page.app.goHome();
            else pageStack.pop();
            page.client.bootstrapped = false;
            page.client.everOnline = false;
            page.client.start();
        }
    }
}
