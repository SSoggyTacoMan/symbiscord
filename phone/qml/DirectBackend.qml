// Direct mode's "relay inside the app": wires js/direct.js to the phone.
//
// direct.js speaks the relay protocol (docs/PROTOCOL.md) in process. This item gives it
// what it needs from Qt: timers, XMLHttpRequest, the settings database, two WebSockets
// (Discord's gateway and its QR sign-in gateway) and the C++ `native` helpers.
// Client.qml loads it only in direct mode, through a Loader.
import QtQuick 1.1
import Symbiscord 1.0
import "js/direct.js" as D
import "js/emoji.js" as Emoji
import "js/pending.js" as Pending

Item {
    id: backend
    visible: false
    property bool stopped: false

    // ---- what Client.qml calls ----
    function request(method, path, body, cb, timeoutMs) { return D.request(method, path, body, cb, timeoutMs); }
    function imageUrl(path) { return D.imageUrl(path); }
    function shutdown() {
        stopped = true;
        D.shutdown();
        for (var id in Pending.calls) {
            if (!Pending.calls.hasOwnProperty(id)) continue;
            var entry = Pending.calls[id];
            if (entry.owner !== backend) continue;
            clearTimeout(entry.guard);
            delete Pending.calls[id];
            native.httpAbort(Number(id));
        }
    }

    DirectSocket {
        id: gwSocket
        onOpened: D.gwOpened()
        onMessage: D.gwMessage(text)
        onClosed: D.gwClosed(code, reason)
    }

    DirectSocket {
        id: raSocket
        onOpened: D.raOpened()
        onMessage: D.raMessage(text)
        onClosed: D.raClosed(code, reason)
    }

    // ---- timers: a handle object, so a fired (destroyed) Timer is never touched again
    Component { id: timerComponent; Timer { repeat: false } }

    function setTimeout(fn, ms) {
        var h = { timer: null, done: false };
        h.timer = timerComponent.createObject(backend, { interval: Math.max(0, Math.floor(ms)) });
        h.timer.triggered.connect(function () {
            if (h.done) return;
            h.done = true;
            h.timer.destroy();
            fn();
        });
        h.timer.start();
        return h;
    }

    function clearTimeout(h) {
        if (!h || h.done) return;
        h.done = true;
        h.timer.stop();
        h.timer.destroy();
    }

    // ---- HTTP to discord.com. The network manager adds the browser headers QML may
    // not set (pinning.h + native.setDiscordHeaders).
    // Qt 4.7's XMLHttpRequest only allows GET, HEAD, POST and PUT: PATCH (edit) and
    // DELETE (delete, remove a reaction) go through native.httpCustom instead.
    function http(method, url, headers, body, cb) {
        if (method === "PATCH" || method === "DELETE") return nativeHttp(method, url, headers, body, cb);
        var xhr = new XMLHttpRequest();
        var finished = false;
        var guard = setTimeout(function () {
            if (finished) return;
            finished = true;
            xhr.abort();
            cb(0, "", null);
        }, 20000);
        xhr.onreadystatechange = function () {
            if (xhr.readyState !== 4 || finished) return;
            finished = true;
            clearTimeout(guard);
            var retry = null;
            try { retry = xhr.getResponseHeader("Retry-After"); } catch (e) {}
            cb(xhr.status, xhr.responseText, retry);
        };
        xhr.open(method, url);
        for (var k in headers) {
            if (headers.hasOwnProperty(k) && headers[k] !== null && headers[k] !== undefined)
                xhr.setRequestHeader(k, String(headers[k]));
        }
        if (body !== null && body !== undefined) xhr.send(body);
        else xhr.send();
    }

    function nativeHttp(method, url, headers, body, cb) {
        var hs = {};
        for (var k in headers)
            if (headers.hasOwnProperty(k) && headers[k] !== null && headers[k] !== undefined) hs[k] = String(headers[k]);
        track(native.httpCustom(method, url, hs, body === null || body === undefined ? "" : String(body)), cb, 20000);
    }

    // A photo as multipart/form-data (native: XHR can't send binary). Two minutes:
    // shrinking a 12 MP photo and sending ~900 KB over 3G both take a while.
    function upload(url, headers, fields, fileField, path, cb) {
        var hs = {};
        for (var k in headers)
            if (headers.hasOwnProperty(k) && headers[k] !== null && headers[k] !== undefined) hs[k] = String(headers[k]);
        track(native.uploadPhoto(url, hs, fields, fileField, path), cb, 120000);
    }
    function uploadVoice(url, headers, fields, fileField, path, cb) {
        var hs = {};
        for (var k in headers)
            if (headers.hasOwnProperty(k) && headers[k] !== null && headers[k] !== undefined) hs[k] = String(headers[k]);
        track(native.uploadVoice(url, hs, fields, fileField, path), cb, 120000);
    }

    // Answers native request `id` through httpDone, or gives up after `ms`.
    function track(id, cb, ms) {
        if (!id) {
            setTimeout(function () { if (!stopped) cb(0, "", null); }, 0);
            return;
        }
        var entry = { owner: backend, cb: cb, guard: null };
        entry.guard = setTimeout(function () {
            if (Pending.calls[id] !== entry) return;
            delete Pending.calls[id];
            native.httpAbort(id);
            cb(0, "", null);
        }, ms);
        Pending.calls[id] = entry;
    }

    Connections {
        target: native
        onHttpDone: {
            var entry = Pending.calls[id];
            if (!entry || entry.owner !== backend) return;
            delete Pending.calls[id];
            backend.clearTimeout(entry.guard);
            entry.cb(status, body, retryAfter === "" ? null : retryAfter);
        }
    }

    // ---- storage: the app's private settings database (also holds the token here)
    function db() { return openDatabaseSync("Symbiscord", "1.0", "Symbiscord settings", 100000); }

    function kvGet(k) {
        var v = null;
        db().transaction(function (tx) {
            tx.executeSql("CREATE TABLE IF NOT EXISTS direct_kv(k TEXT UNIQUE, v TEXT)");
            var r = tx.executeSql("SELECT v FROM direct_kv WHERE k=?", [k]);
            if (r.rows.length > 0) v = r.rows.item(0).v;
        });
        return v;
    }

    function kvSet(k, v) {
        db().transaction(function (tx) {
            tx.executeSql("CREATE TABLE IF NOT EXISTS direct_kv(k TEXT UNIQUE, v TEXT)");
            if (v === null || v === undefined) tx.executeSql("DELETE FROM direct_kv WHERE k=?", [k]);
            else tx.executeSql("INSERT OR REPLACE INTO direct_kv VALUES(?, ?)", [k, String(v)]);
        });
    }

    // ---- QR sign-in key (RSA-2048 on a worker thread: tens of seconds on an N8)
    Connections {
        target: native
        onRaReady: D.cryptoDone(true, "")
        onRaFailed: D.cryptoDone(false, reason)
    }

    Component.onCompleted: {
        D.init({
            now: function () { return new Date().getTime(); },
            // closures, not bare method references: safest across Qt 4.7/4.8
            setTimeout: function (fn, ms) { return backend.setTimeout(fn, ms); },
            clearTimeout: function (h) { backend.clearTimeout(h); },
            log: function (s) { console.log(s); },
            http: function (m, u, h, b, cb) { backend.http(m, u, h, b, cb); },
            upload: function (u, h, f, ff, p, cb) { backend.upload(u, h, f, ff, p, cb); },
            uploadVoice: function (u, h, f, ff, p, cb) { backend.uploadVoice(u, h, f, ff, p, cb); },
            gw: {
                open: function (url, origin) { gwSocket.open(url, origin); },
                send: function (text) { gwSocket.send(text); },
                close: function (code) { gwSocket.close(code); }
            },
            ra: {
                open: function (url, origin) { raSocket.open(url, origin); },
                send: function (text) { raSocket.send(text); },
                close: function (code) { raSocket.close(code); }
            },
            kvGet: function (k) { return backend.kvGet(k); },
            kvSet: function (k, v) { backend.kvSet(k, v); },
            randomHex: function (n) { return native.randomHex(n); },
            setDiscordHeaders: function (h) { native.setDiscordHeaders(h); },
            setQrText: function (t) { native.setQrText(t); },
            crypto: {
                prepare: function () { native.raPrepare(); },
                hasKey: function () { return native.raHasKey(); },
                publicKey: function () { return native.raPublicKey(); },
                fingerprint: function () { return native.raFingerprint(); },
                decryptB64Url: function (b) { return native.raDecryptBase64Url(b); },
                decryptText: function (b) { return native.raDecryptText(b); },
                forget: function () { native.raForget(); }
            },
            emoji: { TABLE: Emoji.TABLE, LONGEST: Emoji.LONGEST }
        });
    }
}
