// Client: all networking, state and models. Pages bind to its properties and
// call its functions; nothing in here ever blocks the UI thread (XHR is async).
import QtQuick 1.1
import "js/util.js" as U
import "js/state.js" as S
import "js/mute.js" as Mute
import "js/emojibar.js" as EB
import "js/pending.js" as Pending
import "js/config.js" as C

Item {
    id: client
    visible: false

    // ---- configuration (persisted) ------------------------------------------
    // mode "relay": everything goes through your relay (docs/PROTOCOL.md).
    // mode "direct": the same protocol, answered in process by DirectBackend.qml, which
    // talks to Discord itself (docs/DIRECT-MODE.md). Everything below works the same.
    property string mode: "relay"
    property bool direct: mode === "direct"
    property string relayUrl: ""
    property string relayKey: ""
    property int connectionId: 0  // changes with backend settings or account logout
    property bool configured: direct || relayUrl !== ""

    // ---- connection --------------------------------------------------------
    property string connState: "idle"     // idle | connecting | online | offline | auth
    property string connDetail: ""
    property bool everOnline: false
    property bool ready: true             // relay <-> Discord gateway up
    property string stopped: ""           // direct mode: why the gateway stopped retrying
    property string epoch: ""
    property int seq: 0
    property bool bootstrapped: false
    property bool signedIn: true          // relay is signed in to a Discord account

    // ---- navigation ----------------------------------------------------------
    property string meId: ""             // your Discord id (keys per-account settings); a string, never a real
    property string meName: ""
    property string meAvatar: ""
    property bool statusPending: false
    property int statusRevision: 0
    property int statusRequest: 0
    property string confirmedStatus: "online"
    property string myStatus: "online"    // online | idle | dnd | invisible (the account's)
    property int dmMentions: 0            // unread pings across DMs, for the DMs tab
    property int dmUnread: 0              // DM conversations with anything unread
    property int chatMentions: 0          // unread pings across the Chats tab (muted ones too), for its label
    property string currentGuild: ""
    property string currentGuildName: ""
    property string currentChannel: ""
    property string currentChannelName: ""
    property string currentChannelPrefix: "#"   // "#" channel, "@" DM, "" group DM
    property string currentTopic: ""

    // ---- conversation ------------------------------------------------------
    property bool loadingMessages: false
    property bool messagesFailed: false
    property bool loadingOlder: false
    property bool moreBefore: false
    property string typingText: ""
    property string rateNote: ""
    property bool viewerAtBottom: true    // set by ChatPage
    property string focusMid: ""          // a message to show when the channel loads (from Mentions)
    property bool chatVisible: false      // ChatPage is the active page
    property bool appActive: Qt.application.active
    property int muteRev: 0               // bumps when a mute changes: list rows re-read isMuted()

    property alias guildModel: guildModel
    property alias channelModel: channelModel
    property alias messageModel: messageModel
    // A new backend or account: pings and pins fetched for the old one don't apply.
    onConnectionIdChanged: {
        statusPending = false;
        statusRequest++;
        mentionModel.clear();
        mentionsLoaded = false;
        mentionsMore = false;
        mentionsNext = "";
        mentionsLoading = false;
        mentionsFailed = false;
        pinModel.clear();
        pinsChannel = "";
        pinsLoading = false;
        pinsFailed = false;
    }

    property alias dmModel: dmModel
    property alias chatModel: chatModel
    property alias mentionModel: mentionModel
    property alias pinModel: pinModel

    // Mentions inbox and pins: fetched on demand, never cached.
    property bool mentionsLoading: false
    property bool mentionsFailed: false
    property bool mentionsMore: false
    property string mentionsNext: ""     // where "Older mentions" continues from
    property bool mentionsLoaded: false
    property int mentionsGen: 0
    property string pinsChannel: ""
    property bool pinsLoading: false
    property bool pinsFailed: false
    property int pinsGen: 0
    property int emojiGen: 0              // bumped when the emoji cache is reset: late answers are dropped

    signal appended(int count, bool mine)
    signal prepended(int count)
    signal olderDone(bool ok)       // a loadOlder() request finished: ok even when the page was empty
    signal reloaded()
    signal channelOpened(string cid)
    signal channelGone()
    signal ping(string author, string text, string channelName, string channelId)
    signal notice(string text)
    signal signInNeeded()

    // Direct mode's in-app relay. Loaded only in direct mode (its emoji table is big).
    Loader {
        id: directLoader
        source: client.direct ? "DirectBackend.qml" : ""
        onStatusChanged: if (status === Loader.Error)
            console.log("direct: DirectBackend.qml failed to load; direct mode can't work in this build");
    }
    // The in-app relay didn't load (a QML/JS error this phone's engine rejects). Pages
    // say so instead of "Can't reach Discord", which would send the user to their WLAN.
    property bool directBroken: direct && directLoader.status === Loader.Error

    ListModel { id: guildModel }      // gid, name, icon, unread, mentions, hasUnread (servers only)
    ListModel { id: dmModel }         // cid, name, icon, kind, unread, mentions, hasUnread (most recent first)
    ListModel { id: chatModel }       // cid, name, sub, icon, unread, mentions, hasUnread: Home's Chats tab (syncChats)
    ListModel { id: mentionModel }    // U.toItem() + cid, where
    ListModel { id: pinModel }        // U.toItem()

    // ---- voice messages: one plays at a time. The file is downloaded first (relay:
    // MP3 made from Discord's Opus; direct: plain audio files only), then played.
    property string playingVoice: ""      // mid
    property string voiceState: ""        // "" | loading | playing | paused
    property int voiceDownload: 0
    property int voicePos: voiceLoader.item ? voiceLoader.item.position : 0
    property int voiceDur: voiceLoader.item ? voiceLoader.item.duration : 0
    Loader { id: voiceLoader; source: "VoicePlayer.qml" }
    Connections {
        target: voiceLoader.item
        onEnded: client.stopVoice()
        onFailed: { client.stopVoice(); client.notice("Couldn't play the voice message."); }
        onPlayingChanged: if (client.voiceState !== "loading" && client.playingVoice !== "")
                              client.voiceState = voiceLoader.item.playing ? "playing" : "paused"
    }
    function stopVoice() {
        if (voiceDownload) native.httpAbort(voiceDownload);
        voiceDownload = 0;
        if (voiceLoader.item) voiceLoader.item.stop();
        playingVoice = "";
        voiceState = "";
    }
    function playVoice(mid, src, opus) {
        if (mid === playingVoice && voiceState !== "loading" && voiceLoader.item) {
            voiceLoader.item.toggle();
            return;
        }
        stopVoice();
        if (!voiceLoader.item) return notice("This phone can't play audio (Qt Multimedia is missing).");
        var url, headers = {};
        if (direct) {
            if (opus) return notice("Voice messages from the Discord apps only play in relay mode: this phone can't decode them.");
            var m = /[?&]u=([^&]+)/.exec(src);
            url = m ? decodeURIComponent(m[1]) : "";
        } else {
            url = relayUrl + src;
            headers["X-Relay-Key"] = relayKey;
        }
        var id = url !== "" ? native.download(url, headers) : 0;
        if (!id) return notice("Couldn't play the voice message.");
        playingVoice = mid;
        voiceState = "loading";
        voiceDownload = id;
    }

    // ---- GIFs: one plays at a time (memory and CPU), picked by tapping its still.
    property string playingGif: ""        // mid of the message whose GIF animates
    property alias gifModel: gifModel
    ListModel { id: gifModel }            // {url, title, preview, src, ratio}
    property bool gifsLoading: false
    property bool gifsFailed: false
    property int gifsGen: 0
    function loadGifs(q) {
        var gen = ++gifsGen, conn = connectionId;
        gifsLoading = true;
        gifsFailed = false;
        request("GET", "/gifs?q=" + encodeURIComponent(q || ""), null, function (status, d) {
            if (gen !== client.gifsGen || conn !== client.connectionId) return;
            client.gifsLoading = false;
            gifModel.clear();
            if (status !== 200 || !d || !d.gifs) {
                client.gifsFailed = true;
                return;
            }
            for (var i = 0; i < d.gifs.length; i++) {
                var g = d.gifs[i];
                gifModel.append({ url: String(g.url), title: String(g.title || ""),
                                  preview: g.preview ? String(g.preview) : "", src: g.src ? String(g.src) : "",
                                  ratio: g.w > 0 && g.h > 0 ? g.h / g.w : 0.75 });
            }
        }, 15000);
    }
    ListModel { id: galleryModel }    // path: the phone's pictures, newest first
    property alias galleryModel: galleryModel
    property bool galleryScanning: false

    function scanGallery() {
        galleryScanning = true;
        native.galleryScan(240);
    }
    ListModel { id: channelModel }    // cid, name, category, topic, unread, mentions, hasUnread
    ListModel { id: messageModel }    // see U.toItem()

    // ======================================================================
    // Settings (QML offline storage = SQLite on the phone)
    // ======================================================================
    function db() {
        return openDatabaseSync("Symbiscord", "1.0", "Symbiscord settings", 100000);
    }
    function setting(k, dflt) {
        var v = dflt;
        db().transaction(function (tx) {
            tx.executeSql("CREATE TABLE IF NOT EXISTS kv(k TEXT UNIQUE, v TEXT)");
            var r = tx.executeSql("SELECT v FROM kv WHERE k=?", [k]);
            if (r.rows.length > 0) v = r.rows.item(0).v;
        });
        return v;
    }
    function setSetting(k, v) {
        db().transaction(function (tx) {
            tx.executeSql("CREATE TABLE IF NOT EXISTS kv(k TEXT UNIQUE, v TEXT)");
            tx.executeSql("INSERT OR REPLACE INTO kv VALUES(?, ?)", [k, String(v)]);
        });
    }
    function loadSettings() {
        mode = setting("mode", "relay") === "direct" ? "direct" : "relay";
        relayUrl = setting("relayUrl", "");
        relayKey = setting("relayKey", "");
        native.setRelayUrl(relayUrl);   // the only host whose certificate may be pinned
        native.setRelayUploadTarget(relayUrl, relayKey);
        // Drafts survive an app restart; they are cleared on sign-out.
        var d = setting("drafts", "");
        try { S.drafts = d ? (JSON.parse(d) || {}) : {}; } catch (e) { S.drafts = {}; }
        S.muted = Mute.parse(setting("muted", ""));
        muteRev++;
    }
    function saveRelay(url, key) {
        url = U.trim(url);
        if (url.indexOf("://") < 0) url = "https://" + url;
        url = url.replace(/\/+$/, "");
        key = U.trim(key);
        if (url !== relayUrl || key !== relayKey) {
            connectionId++;
            // In-flight history from the old connection is now rejected; don't leave
            // its loading state behind.
            loadingMessages = false;
            loadingOlder = false;
            // A different relay address can be a different Discord account: don't show
            // its channels the previous account's drafts. A key correction keeps them.
            if (url !== relayUrl) {
                S.drafts = {};
                setSetting("drafts", "");
            }
            // Sends that were in flight belonged to the old relay. Never flush them
            // automatically through a possibly different account; leave them for the
            // user to retry or discard.
            outboxGen++;
            for (var i = 0; i < S.outbox.length; i++) {
                S.outbox[i].state = "failed";
                setSendState(S.outbox[i].nonce, "failed", "Not sent: connection changed. Tap to retry.");
            }
        }
        relayUrl = url;
        relayKey = key;
        native.setRelayUploadTarget(relayUrl, relayKey);
        setSetting("relayUrl", relayUrl);
        setSetting("relayKey", relayKey);
        native.setRelayUrl(relayUrl);
    }

    // Switch between relay and direct mode. Everything shown so far belongs to the old
    // mode's account and connection, so it is dropped; start() then loads the new one.
    function setMode(m) {
        m = m === "direct" ? "direct" : "relay";
        if (m === mode) return;
        connectionId++;
        if (directLoader.item) directLoader.item.shutdown();
        pollGen++;
        connGen++;
        outboxGen++;
        if (S.pollXhr) {
            try { S.pollXhr.abort(); } catch (e) {}
            S.pollXhr = null;
        }
        reconnectTimer.stop();
        S.guilds = [];
        S.channels = {};
        S.order = {};
        S.unread = {};
        S.cache = {};
        S.cacheOrder = [];
        S.emojis = {};
        emojiGen++;
        S.typing = {};
        S.outbox = [];
        S.drafts = {};
        S.lastTypingSent = 0;
        setSetting("drafts", "");
        guildModel.clear();
        channelModel.clear();
        messageModel.clear();
        dmModel.clear();
        chatModel.clear();
        S.touched = {};
        dmMentions = 0;
        dmUnread = 0;
        chatMentions = 0;
        meAvatar = "";
        confirmStatus("online");
        currentGuild = "";
        currentGuildName = "";
        currentChannel = "";
        currentChannelName = "";
        currentChannelPrefix = "#";
        currentTopic = "";
        typingText = "";
        rateNote = "";
        loadingMessages = false;
        messagesFailed = false;
        loadingOlder = false;
        moreBefore = false;
        pendingChannel = "";
        setSetting("lastChannel", "");
        epoch = "";
        seq = 0;
        bootstrapped = false;
        everOnline = false;
        stopped = "";
        signedIn = true;
        connState = "idle";
        connDetail = "";
        backoffStep = 0;
        mode = m;
        setSetting("mode", m);
    }
    function lastChannel() {
        return { guild: setting("lastGuild", ""), channel: setting("lastChannel", ""),
                 guildName: setting("lastGuildName", ""), channelName: setting("lastChannelName", ""),
                 channelPrefix: setting("lastChannelPrefix", "#") };
    }

    // Show the last channel immediately (names from settings, skeleton rows) and
    // load it for real as soon as /bootstrap lands.
    property string pendingChannel: ""
    function resume(last) {
        currentGuild = last.guild;
        currentGuildName = last.guildName;
        currentChannelName = last.channelName;
        currentChannelPrefix = last.channelPrefix !== undefined ? last.channelPrefix : "#";
        loadingMessages = true;
        messagesFailed = false;
        pendingChannel = last.channel;
    }

    // ======================================================================
    // HTTP
    // ======================================================================
    Component { id: timerComponent; Timer { repeat: false } }

    // cb(status, json). status 0 = network error / timeout. Returns the xhr.
    function request(method, path, body, cb, timeoutMs, baseOverride, keyOverride) {
        if (direct && !baseOverride) {
            if (directLoader.item) return directLoader.item.request(method, path, body, cb, timeoutMs);
            if (directLoader.status === Loader.Error) {
                cb(0, null);    // directBroken tells the pages why
                return null;
            }
            // First direct-mode launch: the backend's Loader is still loading. Give it
            // a moment instead of reporting a false connection failure.
            var waiter = timerComponent.createObject(client, { interval: 100 });
            waiter.triggered.connect(function () {
                waiter.destroy();
                if (direct && directLoader.item) directLoader.item.request(method, path, body, cb, timeoutMs);
                else cb(0, null);
            });
            waiter.start();
            return null;
        }
        var xhr = new XMLHttpRequest();
        var finished = false;
        var timer = timerComponent.createObject(client, { interval: timeoutMs || 15000 });
        timer.triggered.connect(function () {
            if (!finished) {
                finished = true;
                xhr.abort();
                cb(0, null);
            }
            timer.destroy();
        });
        xhr.onreadystatechange = function () {
            if (xhr.readyState !== 4 || finished) return;
            finished = true;
            timer.stop();
            timer.destroy();
            var data = null;
            try { data = JSON.parse(xhr.responseText); } catch (e) { data = null; }
            cb(xhr.status, data);
        };
        xhr.open(method, (baseOverride || relayUrl) + path);
        var key = keyOverride !== undefined ? keyOverride : relayKey;
        if (key !== "") xhr.setRequestHeader("X-Relay-Key", key);
        timer.start();
        if (body) {
            xhr.setRequestHeader("Content-Type", "application/json");
            xhr.send(JSON.stringify(body));
        } else {
            xhr.send();
        }
        return xhr;
    }

    // Absolute URL for a relay-relative media path (Image can't send headers: key goes in the query).
    function mediaUrl(path) {
        if (!path) return "";
        if (path.indexOf("file:") === 0) return path;   // a local photo (being sent)
        if (direct) return directLoader.item ? directLoader.item.imageUrl(path) : "";
        return relayUrl + path + "&key=" + encodeURIComponent(relayKey);
    }

    // Onboarding check. cb(ok, message)
    function testRelay(url, key, cb) {
        url = U.trim(url);
        if (url.indexOf("://") < 0) url = "https://" + url;
        url = url.replace(/\/+$/, "");
        var previous = relayUrl;
        native.setRelayUrl(url);        // its certificate is remembered on this first contact
        request("GET", "/health", null, function (status, d) {
            var ok = false, msg;
            if (status === 0) msg = "Can't reach " + url + ". Same WLAN? Is the relay running?";
            else if (!d || d.app !== "symrelay") msg = "Something answered, but it isn't the relay.";
            else if (!d.authed) msg = "Wrong relay key.";
            else if (d.me && !d.me.id) { ok = true; msg = "Connected. Next: sign in to Discord."; }
            else if (!d.ready) { ok = true; msg = "Connected. The relay is still logging in to Discord."; }
            else { ok = true; msg = "Connected as " + d.me.name + "."; }
            // Restore the saved host either way: the setup page calls saveRelay() on
            // success, and an abandoned test must not leave the pin on an unsaved host.
            native.setRelayUrl(previous);
            cb(ok, msg);
        }, 8000, url, key);
    }

    // First run: which way in works on this phone? Both probes run at once.
    // cb({ direct: bool, relay: bool, relayUrl: string })
    //  direct: discord.com answered over TLS 1.2 (Reborn-style firmware): no relay needed.
    //  relay:  the built-in relay address answered as a symrelay.
    function probe(cb) {
        var found = { direct: false, relay: false, relayUrl: C.DEFAULT_RELAY };
        var left = 2;
        function one() { if (--left === 0) cb(found); }
        request("GET", "/api/v9/gateway", null, function (st, d) {
            found.direct = st === 200 && !!(d && d.url);
            one();
        }, 9000, "https://discord.com", "");
        if (C.DEFAULT_RELAY === "") { one(); return; }
        var previous = relayUrl;
        native.setRelayUrl(C.DEFAULT_RELAY);   // first contact remembers its certificate
        request("GET", "/health", null, function (st, d) {
            native.setRelayUrl(previous);
            found.relay = st === 200 && !!(d && d.app === "symrelay");
            one();
        }, 9000, C.DEFAULT_RELAY, "");
    }

    // ======================================================================
    // Discord sign-in. Relay mode: the token stays on the relay; the phone only shows
    // the QR. Direct mode: the phone signs in itself and keeps the token.
    // ======================================================================
    // cb(status, data): the login page needs the status to show relay/Discord errors.
    function loginStatus(cb) {
        request("GET", "/login", null, function (st, d) { cb(st, d); }, 10000);
    }
    function startQr(cb) { request("POST", "/login/qr", {}, function (st, d) { cb(st === 200 ? d : null); }, 10000); }
    function qrUrl(serial) {
        if (direct) return "image://symbiscord/qr/" + serial;
        return relayUrl + "/login/qr.png?n=" + serial + "&key=" + encodeURIComponent(relayKey);
    }
    // Both modes: direct keeps it on the phone, relay mode hands it to the relay. cb(ok, message)
    function signInWithToken(token, cb) {
        request("POST", "/login/token", { token: token }, function (st, d) {
            if (st === 200) return cb(true, "");
            if (st === 0) return cb(false, direct ? "Can't reach Discord. Check the connection."
                                                  : "Can't reach the relay. Check the connection.");
            if (st === 401) return cb(false, "The relay rejected the key. Check Connection settings.");
            cb(false, d && d.detail ? d.detail : "Sign-in failed (" + st + ").");
        }, 30000);   // the relay asks Discord first (up to 15 s)
    }
    function signOut(cb) {
        var originalMode = mode;
        var originalConnection = connectionId;
        request("POST", "/logout", { confirm: "yes" }, function (st, d) {
            if (mode !== originalMode || connectionId !== originalConnection) return;
            if (st === 200) {
                connectionId++;
                // Leave the old account's screens at once, even if bootstrap is slow.
                connGen++;          // a bootstrap from before the logout must not win
                pollGen++;
                if (S.pollXhr) {
                    try { S.pollXhr.abort(); } catch (e) {}
                    S.pollXhr = null;
                }
                reconnectTimer.stop();
                backoffStep = 0;
                ready = false;
                stopped = "";
                everOnline = false;
                signedIn = false;
                S.outbox = [];
                S.drafts = {};
                setSetting("drafts", "");
                clearMutes();
                outboxGen++;
                stopVoice();
                native.clearVoiceCache();   // recordings and played voice messages
                signInNeeded();
                bootstrap(null);
            }
            if (cb) cb(st === 200);
        }, 15000);
    }

    // ======================================================================
    // Startup / bootstrap
    // ======================================================================
    function start() {
        connGen++;              // a newer connection attempt supersedes older replies
        pollGen++;              // and stop the old long-poll from delivering stale events
        if (S.pollXhr) {
            try { S.pollXhr.abort(); } catch (e) {}
            S.pollXhr = null;
        }
        connState = "connecting";
        bootstrap(function (ok) {
            if (ok) restartPoll();
        });
    }

    function bootstrap(done) {
        var gen = connGen;      // a mode change invalidates this reply
        request("GET", "/bootstrap", null, function (status, d) {
            if (gen !== connGen) return;
            if (status === 200 && d) {
                applyBootstrap(d);
                setOnline();
                if (done) done(true);
            } else {
                failConnection(status);
                if (done) done(false);
            }
        }, 20000);
    }

    function applyBootstrap(d) {
        epoch = d.epoch;
        seq = d.seq;
        ready = d.ready;
        stopped = d.stopped || "";
        meId = d.me && d.me.id ? String(d.me.id) : "";
        meName = d.me ? d.me.name : "";
        meAvatar = d.me && d.me.avatar ? d.me.avatar : "";
        signedIn = d.signed_in !== false;
        if (d.me && signedIn && !statusPending) confirmStatus(d.me.status);
        if (!signedIn) {
            S.guilds = [];
            S.channels = {};
            S.order = {};
            S.unread = {};
            S.cache = {};
            S.emojis = {};
            emojiGen++;
            S.cacheOrder = [];
            S.typing = {};
            S.drafts = {};
            S.outbox = [];
            S.lastTypingSent = 0;
            setSetting("drafts", "");           // the next account must not see these
            clearMutes();
            outboxGen++;                        // pending 429 retries belong to no one
            guildModel.clear();
            channelModel.clear();
            messageModel.clear();
            dmModel.clear();
            chatModel.clear();
            S.touched = {};
            mentionsGen++;
            pinsGen++;
            mentionsLoading = false;
            mentionsFailed = false;
            pinsLoading = false;
            pinsFailed = false;
            statusPending = false;
            statusRequest++;
            mentionModel.clear();
            pinModel.clear();
            mentionsLoaded = false;
            mentionsMore = false;
            mentionsNext = "";
            pinsChannel = "";
            confirmStatus("online");
            dmMentions = 0;
            dmUnread = 0;
            chatMentions = 0;
            currentGuild = "";
            currentGuildName = "";
            currentChannel = "";
            currentChannelName = "";
            currentChannelPrefix = "#";
            currentTopic = "";
            typingText = "";
            rateNote = "";
            loadingMessages = false;
            messagesFailed = false;
            loadingOlder = false;
            moreBefore = false;
            pendingChannel = "";
            ready = false;
            everOnline = false;
            setSetting("lastChannel", "");      // the next account won't have it
            bootstrapped = true;
            signInNeeded();
            return;
        }
        S.guilds = d.guilds;
        S.channels = {};
        S.order = {};
        S.unread = {};
        for (var i = 0; i < d.guilds.length; i++) {
            var g = d.guilds[i];
            S.order[g.id] = [];
            for (var j = 0; j < g.channels.length; j++) {
                var c = g.channels[j];
                S.channels[c.id] = { id: c.id, name: c.name, guild: g.id, category: c.category || "",
                                     topic: c.topic || "", kind: c.kind || "text", icon: c.icon || "" };
                S.unread[c.id] = { unread: c.unread, mentions: c.mentions, has_unread: c.has_unread };
                S.order[g.id].push(c.id);
            }
        }
        rebuildGuildModel();
        if (currentGuild !== "") openGuild(currentGuild);
        var currentGone = currentChannel !== "" && !S.channels[currentChannel];
        if (currentGone) {
            // The open channel was deleted, or we lost access to it.
            currentChannel = "";
            currentChannelName = "";
            currentChannelPrefix = "#";
            currentTopic = "";
            messageModel.clear();
            loadingMessages = false;
            messagesFailed = false;
            loadingOlder = false;
            moreBefore = false;
        }
        bootstrapped = true;
        if (currentGone) channelGone();
        if (pendingChannel !== "") {           // app launch: resume the last channel
            var p = pendingChannel;
            pendingChannel = "";
            if (S.channels[p]) openChannel(p);
            else {
                loadingMessages = false;
                messagesFailed = false;
                channelGone();
            }
        }
    }

    function guildTotals(gid) {
        var t = { unread: 0, mentions: 0, has: false };
        var ids = S.order[gid] || [];
        for (var i = 0; i < ids.length; i++) {
            var u = S.unread[ids[i]];
            if (!u) continue;
            t.unread += u.unread;
            t.mentions += u.mentions;
            t.has = t.has || u.has_unread;
        }
        return t;
    }

    property string dmGuild: "0"          // DMs and group DMs: one pseudo-server (PROTOCOL.md)

    function rebuildGuildModel() {
        guildModel.clear();
        rebuildDmModel();
        for (var i = 0; i < S.guilds.length; i++) {
            var g = S.guilds[i];
            if (g.id === dmGuild) continue;   // shown on the DMs tab instead
            var t = guildTotals(g.id);
            guildModel.append({ gid: g.id, name: g.name, icon: g.icon || "",
                                unread: t.unread, mentions: t.mentions, hasUnread: t.has });
        }
    }

    function rebuildChannelModel(gid) {
        channelModel.clear();
        var ids = S.order[gid] || [];
        for (var i = 0; i < ids.length; i++) {
            var c = S.channels[ids[i]];
            var u = S.unread[c.id] || { unread: 0, mentions: 0, has_unread: false };
            channelModel.append({ cid: c.id, name: c.name, category: c.category, topic: c.topic,
                                  prefix: prefixFor(c.kind),
                                  unread: u.unread, mentions: u.mentions, hasUnread: u.has_unread });
        }
    }

    function rebuildDmModel() {
        dmModel.clear();
        var ids = S.order[dmGuild] || [];
        for (var i = 0; i < ids.length; i++) {
            var c = S.channels[ids[i]];
            var u = S.unread[c.id] || { unread: 0, mentions: 0, has_unread: false };
            dmModel.append({ cid: c.id, name: c.name, icon: c.icon || "", kind: c.kind,
                             unread: u.unread, mentions: u.mentions, hasUnread: u.has_unread });
        }
        dmTotals();
        syncChats();
    }

    // ---- Chats (Home's first tab): one list like Discord's Wear OS app. Every DM, plus
    // the server channels that pinged you or that you opened in the last week (at most
    // chatOpensMax server channels in all), so busy servers don't flood it. Order: rankChats.
    property int chatOpensMax: 6
    property int chatOpenDays: 7
    property bool chatsDirty: false       // an unread event touched Chats; synced after the batch

    function chatOpens() {
        if (S.opens === null || S.opensFor !== meId) {
            var o = {};
            try { if (meId !== "") o = JSON.parse(setting("chatOpens." + meId, "{}")); } catch (e) { o = {}; }
            S.opens = o && typeof o === "object" ? o : {};
            S.opensFor = meId;
        }
        return S.opens;
    }

    // A server channel you opened: remember it (the newest chatOpensMax, last chatOpenDays days).
    function noteChatOpen(cid) {
        var now = new Date().getTime();
        S.touched[cid] = now;
        var c = S.channels[cid];
        if (!c || c.guild === dmGuild || meId === "") { syncChats(); return; }
        var o = chatOpens(), keys = [];
        o[cid] = now;
        for (var k in o) {
            if (now - o[k] > chatOpenDays * 86400000 || !S.channels[k]) delete o[k];
            else keys.push(k);
        }
        keys.sort(function (a, b) { return o[b] - o[a]; });
        for (var i = chatOpensMax; i < keys.length; i++) delete o[keys[i]];
        setSetting("chatOpens." + meId, JSON.stringify(o));
        syncChats();
    }

    // DECISION POINT for the owner: the order of the Chats tab.
    // rows: [{cid, mentions, hasUnread, t: last new message or open (ms, 0 if none this
    // session), order: Discord's DM order (newest first; server channels after the DMs)}].
    // Default: pings first, then unread, then what moved most recently, then Discord's order.
    function rankChats(rows) {
        rows.sort(function (a, b) {
            return (b.mentions > 0 ? 1 : 0) - (a.mentions > 0 ? 1 : 0)
                || (b.hasUnread ? 1 : 0) - (a.hasUnread ? 1 : 0)
                || b.t - a.t
                || a.order - b.order;
        });
        return rows;
    }

    function guildOf(gid) {
        for (var i = 0; i < S.guilds.length; i++) if (S.guilds[i].id === gid) return S.guilds[i];
        return null;
    }

    function chatRow(cid, order, t) {
        var c = S.channels[cid];
        var u = S.unread[cid] || { unread: 0, mentions: 0, has_unread: false };
        var dm = c.guild === dmGuild, g = dm ? null : guildOf(c.guild);
        return { cid: cid, mentions: u.mentions, hasUnread: u.has_unread, t: t, order: order,
                 row: { cid: cid, name: dm ? c.name : prefixFor(c.kind) + c.name, sub: g ? g.name : "",
                        icon: dm ? (c.icon || "") : (g && g.icon ? g.icon : ""),
                        unread: u.unread, mentions: u.mentions, hasUnread: u.has_unread } };
    }

    // Rebuild the Chats order and patch chatModel in place: a new message usually moves one
    // row, so the list keeps its delegates and scroll position instead of being rebuilt.
    function syncChats() {
        var rows = [], seen = {}, i, cid;
        var dms = S.order[dmGuild] || [];
        for (i = 0; i < dms.length; i++) {
            cid = dms[i];
            if (!S.channels[cid]) continue;
            seen[cid] = true;
            rows.push(chatRow(cid, i, S.touched[cid] || 0));
        }
        var now = new Date().getTime(), o = chatOpens();
        for (cid in S.channels) {
            if (seen[cid]) continue;
            var u = S.unread[cid];
            var opened = o[cid] && now - o[cid] <= chatOpenDays * 86400000 ? o[cid] : 0;
            if (!opened && !(u && u.mentions > 0)) continue;
            rows.push(chatRow(cid, 100000, Math.max(S.touched[cid] || 0, opened)));
        }
        rows = rankChats(rows);
        // At most chatOpensMax server channels, pings included: keep the highest ranked.
        var kept = [], servers = 0, pings = 0;
        for (i = 0; i < rows.length; i++) {
            if (S.channels[rows[i].cid].guild !== dmGuild && ++servers > chatOpensMax) continue;
            kept.push(rows[i]);
            pings += rows[i].mentions;
        }
        rows = kept;
        chatMentions = pings;
        for (i = 0; i < rows.length; i++) {
            var r = rows[i].row, at = -1;
            for (var j = i; j < chatModel.count; j++)
                if (chatModel.get(j).cid === r.cid) { at = j; break; }
            if (at < 0) { chatModel.insert(i, r); continue; }
            if (at !== i) chatModel.move(at, i, 1);
            var cur = chatModel.get(i);
            if (cur.unread !== r.unread) chatModel.setProperty(i, "unread", r.unread);
            if (cur.mentions !== r.mentions) chatModel.setProperty(i, "mentions", r.mentions);
            if (cur.hasUnread !== r.hasUnread) chatModel.setProperty(i, "hasUnread", r.hasUnread);
            if (cur.name !== r.name) chatModel.setProperty(i, "name", r.name);
            if (cur.sub !== r.sub) chatModel.setProperty(i, "sub", r.sub);
            if (cur.icon !== r.icon) chatModel.setProperty(i, "icon", r.icon);
        }
        while (chatModel.count > rows.length) chatModel.remove(chatModel.count - 1);
    }

    function dmTotals() {
        var t = guildTotals(dmGuild), n = 0;
        var ids = S.order[dmGuild] || [];
        for (var i = 0; i < ids.length; i++)
            if (S.unread[ids[i]] && S.unread[ids[i]].has_unread) n++;
        dmMentions = t.mentions;
        dmUnread = n;
    }

    function updateDmRow(cid, u) {
        for (var i = 0; i < dmModel.count; i++) {
            if (dmModel.get(i).cid !== cid) continue;
            dmModel.setProperty(i, "unread", u.unread);
            dmModel.setProperty(i, "mentions", u.mentions);
            dmModel.setProperty(i, "hasUnread", u.has_unread);
            break;
        }
        dmTotals();
    }

    function prefixFor(kind) { return kind === "dm" ? "@" : kind === "group" ? "" : "#"; }

    function openGuild(gid) {
        currentGuild = gid;
        for (var i = 0; i < S.guilds.length; i++)
            if (S.guilds[i].id === gid) currentGuildName = S.guilds[i].name;
        rebuildChannelModel(gid);
    }

    // ======================================================================
    // Connection state + long-poll
    // ======================================================================
    property int pollGen: 0
    property int connGen: 0              // bumped by setMode: old mode's replies are dead
    property int outboxGen: 0            // bumped by setMode: old sends must not retry
    property int backoffStep: 0

    // A new message moves its DM even if it was sent by us or already read.
    function moveDmToTop(cid) {
        var ids = S.order[dmGuild] || [];
        var j = ids.indexOf(cid);
        if (j > 0) { ids.splice(j, 1); ids.unshift(cid); }
        for (var i = 1; i < dmModel.count; i++) {
            if (dmModel.get(i).cid !== cid) continue;
            dmModel.move(i, 0, 1);
            break;
        }
    }

    function setOnline() {
        var wasDown = connState !== "online";
        connState = "online";
        connDetail = "";
        everOnline = true;
        backoffStep = 0;
        if (wasDown) {
            flushOutbox();
            scheduleRead();     // a read that failed while offline goes through now
            // A channel opened while offline has no page yet: load it now.
            if (currentChannel !== "" && messageModel.count === 0 && !loadingMessages)
                openChannel(currentChannel, true);
        }
    }

    function failConnection(status) {
        if (directBroken) {
            // The in-app relay failed to load: retrying cannot fix this build.
            connState = "offline";
            connDetail = "Direct mode didn't start";
            ready = false;
            return;
        }
        if (status === 401) {
            connState = "auth";
            connDetail = "The relay rejected the key.";
            return;
        }
        connState = everOnline ? "connecting" : "offline";
        connDetail = status === 0 ? "Relay unreachable" : "Relay error " + status;
        var delays = [1000, 2000, 4000, 8000, 15000];
        reconnectTimer.interval = delays[Math.min(backoffStep, delays.length - 1)];
        backoffStep++;
        reconnectTimer.restart();
    }

    Timer {
        id: reconnectTimer
        onTriggered: {
            if (!client.bootstrapped || client.epoch === "") client.start();
            else client.restartPoll();
        }
    }

    function restartPoll() {
        pollGen++;
        if (S.pollXhr) {
            try { S.pollXhr.abort(); } catch (e) {}
        }
        poll(pollGen);
    }

    function poll(gen) {
        var path = "/events?since=" + seq + "&epoch=" + epoch + "&timeout=25" +
                   (currentChannel !== "" ? "&channel=" + currentChannel : "");
        S.pollXhr = request("GET", path, null, function (status, d) {
            if (gen !== client.pollGen) return;           // superseded (channel switch)
            if (status === 200 && d) {
                var catchUp = client.connState !== "online" && client.everOnline;
                client.setOnline();
                if (d.reset) {                             // relay restarted or we fell too far behind
                    client.resync();
                    return;
                }
                client.seq = d.seq;
                client.handleEvents(d.events);
                if (catchUp && client.currentChannel !== "") client.fetchNewer();
                client.poll(gen);
            } else {
                client.failConnection(status);
            }
        }, 32000);
    }

    function resync() {
        bootstrap(function (ok) {
            if (!ok) return;
            if (currentChannel !== "") openChannel(currentChannel, true);
            restartPoll();
        });
    }

    // ======================================================================
    // Events
    // ======================================================================
    function handleEvents(events) {
        for (var i = 0; i < events.length; i++) {
            var e = events[i];
            if (e.type === "msg") {
                if (e.channel === currentChannel) {
                    delete S.typing[e.message.author.name];
                    addToCache(e.channel, [e.message]);
                    appendMessages([e.message]);
                }
            } else if (e.type === "edit") {
                updateCached(e.channel, e.message);
                if (e.channel === currentChannel) applyEdit(e.message);
            } else if (e.type === "del") {
                removeCached(e.channel, e.id);
                if (e.channel === currentChannel) removeMessage(e.id);
            } else if (e.type === "typing") {
                if (e.channel === currentChannel) {
                    S.typing[e.user] = new Date().getTime();
                    updateTyping();
                }
            } else if (e.type === "unread") {
                applyUnread(e);
            } else if (e.type === "status") {
                ready = e.ready;
                stopped = e.stopped || "";
            } else if (e.type === "presence") {
                confirmStatus(e.status);
            } else if (e.type === "tree") {
                bootstrap(null);
            }
        }
        if (chatsDirty) {          // once per batch: a busy poll can carry many unread events
            chatsDirty = false;
            syncChats();
        }
    }

    function applyUnread(e) {
        var prevUnread = S.unread[e.channel] || { unread: 0, mentions: 0, has_unread: false };
        S.unread[e.channel] = { unread: e.unread, mentions: e.mentions, has_unread: e.has_unread };
        var i;
        for (i = 0; i < channelModel.count; i++) {
            if (channelModel.get(i).cid === e.channel) {
                channelModel.setProperty(i, "unread", e.unread);
                channelModel.setProperty(i, "mentions", e.mentions);
                channelModel.setProperty(i, "hasUnread", e.has_unread);
                break;
            }
        }
        var ch = S.channels[e.channel];
        // Chats: a new message moves its row up. DMs say so (`activity`); a server channel
        // only matters there if it pinged you or you opened it lately (else skip the work).
        if (ch && (e.activity || e.unread > prevUnread.unread || e.mentions > prevUnread.mentions))
            S.touched[e.channel] = new Date().getTime();
        if (ch && (ch.guild === dmGuild || e.mentions > 0 || prevUnread.mentions > 0 || chatOpens()[e.channel]))
            chatsDirty = true;
        if (ch && ch.guild === dmGuild) {
            if (e.activity) moveDmToTop(e.channel);
            updateDmRow(e.channel, S.unread[e.channel]);
        }
        else if (ch) {
            var t = guildTotals(ch.guild);
            for (i = 0; i < guildModel.count; i++) {
                if (guildModel.get(i).gid === ch.guild) {
                    guildModel.setProperty(i, "unread", t.unread);
                    guildModel.setProperty(i, "mentions", t.mentions);
                    guildModel.setProperty(i, "hasUnread", t.has);
                    break;
                }
            }
        }
        if (e.ping && pingAllowedIn(e.channel, e.guild)) {
            var pch = S.channels[e.channel];
            var pname = String(e.ping.channel_name || "");
            if (pch && (pch.kind === "dm" || pch.kind === "group")) {
                ping(e.ping.author, e.ping.text, pname, e.channel);   // no "#" in DMs
            } else {
                ping(e.ping.author, e.ping.text, "#" + pname, e.channel);
            }
        }
    }

    // ======================================================================
    // Mute (this phone only; see js/mute.js)
    // ======================================================================
    function isMuted(id) { return Mute.has(S.muted, id); }
    // A channel row is muted if the channel is, or its whole server is.
    function channelMuted(cid) {
        var ch = S.channels[cid];
        return Mute.has(S.muted, cid) || (!!ch && ch.guild !== dmGuild && Mute.has(S.muted, ch.guild));
    }
    function setMuted(id, on) {
        if (!Mute.set(S.muted, id, on)) return;
        setSetting("muted", Mute.serialize(S.muted));
        muteRev++;
    }
    function clearMutes() {
        S.muted = {};
        setSetting("muted", "");
        muteRev++;
    }
    // gid: the event's server, for a channel this session doesn't know yet ("0" = DMs).
    function pingAllowedIn(cid, gid) {
        var ch = S.channels[cid];
        var g = ch ? ch.guild : String(gid || dmGuild);
        var dm = g === dmGuild;
        return Mute.pingAllowed(Mute.has(S.muted, cid), !dm && Mute.has(S.muted, g), dm);
    }

    function updateTyping() {
        var now = new Date().getTime();
        var names = [];
        for (var n in S.typing) {
            if (now - S.typing[n] < 9000) names.push(n);
            else delete S.typing[n];
        }
        if (names.length === 0) typingText = "";
        else if (names.length === 1) typingText = names[0] + " is typing…";
        else if (names.length === 2) typingText = names[0] + " and " + names[1] + " are typing…";
        else typingText = "Several people are typing…";
    }
    Timer { interval: 1000; repeat: true; running: client.typingText !== ""; onTriggered: client.updateTyping() }

    // ======================================================================
    // Messages
    // ======================================================================
    function addToCache(cid, msgs) {
        var arr = S.cache[cid] || [];
        for (var i = 0; i < msgs.length; i++) {
            var replaced = false;
            for (var j = arr.length - 1; j >= 0; j--)
                if (String(arr[j].id) === String(msgs[i].id)) { arr[j] = msgs[i]; replaced = true; break; }
            if (!replaced) arr.push(msgs[i]);
        }
        if (arr.length > 60) arr = arr.slice(arr.length - 60);
        S.cache[cid] = arr;
        var idx = S.cacheOrder.indexOf(cid);
        if (idx >= 0) S.cacheOrder.splice(idx, 1);
        S.cacheOrder.push(cid);
        while (S.cacheOrder.length > 6) delete S.cache[S.cacheOrder.shift()];
    }

    // Keep the cached copy in step with edits/deletes: switching away and back must
    // never show the old text or a deleted message again.
    function updateCached(cid, m) {
        var arr = S.cache[cid];
        if (!arr) return;
        for (var i = 0; i < arr.length; i++)
            if (String(arr[i].id) === String(m.id)) { arr[i] = m; return; }
    }
    function removeCached(cid, id) {
        var arr = S.cache[cid];
        if (!arr) return;
        for (var i = 0; i < arr.length; i++)
            if (String(arr[i].id) === String(id)) { arr.splice(i, 1); return; }
    }

    function decorate(item, prev) {
        item.grouped = U.grouped(prev, item);
        item.day = U.dayBreak(prev, item);
        return item;
    }

    function lastItem() {
        return messageModel.count > 0 ? messageModel.get(messageModel.count - 1) : null;
    }

    function indexOfMid(mid) {
        for (var i = messageModel.count - 1; i >= 0; i--)
            if (messageModel.get(i).mid === mid) return i;
        return -1;
    }

    function indexOfNonce(nonce) {
        if (!nonce) return -1;
        for (var i = messageModel.count - 1; i >= 0; i--)
            if (messageModel.get(i).nonce === nonce && messageModel.get(i).sendState !== "") return i;
        return -1;
    }

    // Append server messages (oldest first), de-duplicating and resolving pending sends.
    function appendMessages(msgs) {
        var added = 0, mine = false;
        for (var i = 0; i < msgs.length; i++) {
            var m = msgs[i];
            if (indexOfMid(String(m.id)) >= 0) continue;
            var item = U.toItem(m);
            var p = indexOfNonce(item.nonce);
            if (p >= 0) {
                // Our optimistic bubble came back from Discord: swap in the real thing in place.
                decorate(item, p > 0 ? messageModel.get(p - 1) : null);
                messageModel.set(p, item);
                dropFromOutbox(item.nonce);
                continue;
            }
            messageModel.append(decorate(item, lastItem()));
            added++;
            mine = mine || item.mine;
        }
        if (added > 0) {
            trimModel();
            appended(added, mine);
            scheduleRead();
        }
    }

    // Keep ~100 messages in memory while the user sits at the bottom.
    function trimModel() {
        if (!viewerAtBottom || messageModel.count <= 150) return;
        while (messageModel.count > 100) messageModel.remove(0);
        if (messageModel.count > 0) {
            messageModel.setProperty(0, "grouped", false);
            messageModel.setProperty(0, "day", U.dayLabel(messageModel.get(0).ts));
        }
        moreBefore = true;
    }

    // An "edit" event is a new copy of the message: text, edited flag and reactions.
    function applyEdit(m) {
        var i = indexOfMid(String(m.id));
        if (i < 0) return;
        var item = U.toItem(m);
        messageModel.setProperty(i, "body", item.body);
        messageModel.setProperty(i, "bodyHtml", item.bodyHtml);
        messageModel.setProperty(i, "edited", item.edited);
        messageModel.setProperty(i, "raw", item.raw);
        messageModel.setProperty(i, "reactions", item.reactions);
        messageModel.setProperty(i, "reactLine", item.reactLine);
    }

    function removeMessage(mid) {
        var i = indexOfMid(String(mid));
        if (i < 0) return;
        messageModel.remove(i);
        if (i < messageModel.count) {
            var prev = i > 0 ? messageModel.get(i - 1) : null;
            var cur = messageModel.get(i);
            messageModel.setProperty(i, "grouped", U.grouped(prev, cur));
            messageModel.setProperty(i, "day", U.dayBreak(prev, cur));
        }
    }

    function fillModel(msgs) {
        messageModel.clear();
        var prev = null;
        for (var i = 0; i < msgs.length; i++) {
            var item = decorate(U.toItem(msgs[i]), prev);
            messageModel.append(item);
            prev = item;
        }
        // Re-attach pending sends for this channel so nothing typed is ever lost.
        for (var j = 0; j < S.outbox.length; j++)
            if (S.outbox[j].channel === currentChannel)
                appendPending(S.outbox[j], S.outbox[j].state || "queued", S.outbox[j].sendNote || "");
        reloaded();
        scheduleRead();     // opening a channel clears its unread state without a scroll
    }

    // Known from /bootstrap (a ping can name a channel that is gone or not loaded yet).
    function hasChannel(cid) { return !!S.channels[cid]; }

    function openChannel(cid, force) {
        playingGif = "";
        if (playingVoice !== "") stopVoice();
        if (cid === currentChannel && !force) return;
        var c = S.channels[cid];
        if (!c) return;
        if (c.guild !== currentGuild) openGuild(c.guild);
        currentChannel = cid;
        currentChannelName = c.name;
        currentChannelPrefix = prefixFor(c.kind);
        currentTopic = c.topic;
        S.typing = {};
        typingText = "";
        rateNote = "";
        setSetting("lastGuild", c.guild);
        setSetting("lastChannel", cid);
        setSetting("lastGuildName", currentGuildName);
        setSetting("lastChannelName", c.name);
        setSetting("lastChannelPrefix", currentChannelPrefix);
        noteChatOpen(cid);
        channelOpened(cid);

        var cached = S.cache[cid];
        if (cached && cached.length && !force) {
            loadingMessages = false;
            messagesFailed = false;
            loadingOlder = false;
            fillModel(cached);                 // instant: show what we had...
            moreBefore = true;
            fetchNewer();                      // ...then catch up quietly
        } else {
            messageModel.clear();
            moreBefore = false;
            loadingOlder = false;
            loadingMessages = true;
            messagesFailed = false;
            var gen = cid;
            var conn = connectionId;
            request("GET", "/messages?channel=" + cid + "&limit=50", null, function (status, d) {
                if (client.currentChannel !== gen || client.connectionId !== conn) return;
                client.loadingMessages = false;
                if (status === 200 && d) {
                    client.messagesFailed = false;
                    S.cache[cid] = [];
                    client.addToCache(cid, d.messages);
                    client.moreBefore = !!d.more_before;
                    client.fillModel(d.messages);
                    client.scheduleRead();
                } else {
                    client.messagesFailed = true;
                    client.notice(status === 0 ? "Couldn't load messages, will retry when online"
                                               : "Couldn't load messages (" + status + ")");
                }
            }, 20000);
        }
        restartPoll();                          // long-poll now filtered to this channel
    }

    // After a reconnect or a cached open: fetch anything newer than what we show.
    function fetchNewer() {
        var last = null;
        for (var i = messageModel.count - 1; i >= 0; i--) {
            if (messageModel.get(i).sendState === "") { last = messageModel.get(i); break; }
        }
        if (!last) return;
        var cid = currentChannel;
        var conn = connectionId;
        request("GET", "/messages?channel=" + cid + "&after=" + last.mid + "&limit=100", null, function (status, d) {
            if (status !== 200 || !d || client.currentChannel !== cid || client.connectionId !== conn) return;
            if (d.gap) {
                S.cache[cid] = [];
                client.addToCache(cid, d.messages);
                client.moreBefore = true;
                client.fillModel(d.messages);
            } else if (d.messages.length) {
                client.addToCache(cid, d.messages);
                client.appendMessages(d.messages);
            }
        }, 20000);
    }

    function loadOlder() {
        if (loadingOlder || !moreBefore || messageModel.count === 0) return;
        var first = messageModel.get(0);
        if (first.sendState !== "") return;
        loadingOlder = true;
        var cid = currentChannel;
        var conn = connectionId;
        request("GET", "/messages?channel=" + cid + "&before=" + first.mid + "&limit=40", null, function (status, d) {
            if (client.currentChannel !== cid || client.connectionId !== conn) return;   // switched away or connection changed while loading
            client.loadingOlder = false;
            if (status !== 200 || !d) { client.olderDone(false); return; }
            client.moreBefore = !!d.more_before;
            var msgs = d.messages;
            if (!msgs.length) { client.olderDone(true); return; }
            var prev = null;
            for (var i = 0; i < msgs.length; i++) {
                var item = client.decorate(U.toItem(msgs[i]), prev);
                messageModel.insert(i, item);
                prev = item;
            }
            // The old first message may now be a continuation of the new last one.
            var n = msgs.length;
            if (n < messageModel.count) {
                messageModel.setProperty(n, "grouped", U.grouped(messageModel.get(n - 1), messageModel.get(n)));
                messageModel.setProperty(n, "day", U.dayBreak(messageModel.get(n - 1), messageModel.get(n)));
            }
            client.prepended(n);
            client.olderDone(true);
        }, 20000);
    }

    // Swipe support: neighbour channel in the current guild (delta = -1 / +1).
    function neighbor(delta) {
        var ids = S.order[currentGuild] || [];
        var i = ids.indexOf(currentChannel);
        if (i < 0 || ids.length < 2) return "";
        return ids[(i + delta + ids.length) % ids.length];
    }

    // ======================================================================
    // Read markers
    // ======================================================================
    Timer { id: readTimer; interval: 1200; onTriggered: client.markRead() }
    function scheduleRead() {
        if (appActive && chatVisible && viewerAtBottom && currentChannel !== "") readTimer.restart();
    }
    onViewerAtBottomChanged: scheduleRead()
    onAppActiveChanged: scheduleRead()
    onChatVisibleChanged: scheduleRead()
    function markRead() {
        if (currentChannel === "") return;
        var u = S.unread[currentChannel];
        if (u && !u.has_unread && u.unread === 0) return;
        request("POST", "/read", { channel: currentChannel }, function () {}, 10000);
    }

    // ======================================================================
    // Sending: optimistic bubble -> outbox -> POST with nonce (safe to retry)
    // ======================================================================
    function appendPending(entry, state, note) {
        var item = U.toItem({
            id: "local-" + entry.nonce, nonce: entry.nonce, ts: Math.floor(new Date().getTime() / 1000),
            author: { id: "me", name: meName || "You", avatar: "/avatar?s=40&name=" + encodeURIComponent(meName || "Y") },
            text: entry.content, html: U.escapeHtml(entry.content), mine: true,
            attachments: entry.photo ? [{ name: "photo.jpg", size: 0, image: true, w: 0, h: 0,
                                          thumb: U.fileUrl(entry.photo) }] : []
        });
        if (entry.voice) {
            item.voiceLocal = entry.voice;
            item.voiceSecs = entry.voiceSecs | 0;
            item.body = "";
            item.bodyHtml = "";
        }
        item.sendState = state;
        item.sendNote = note;
        messageModel.append(decorate(item, lastItem()));
        appended(1, true);
    }

    function setSendState(nonce, state, note) {
        var i = indexOfNonce(nonce);
        if (i >= 0) {
            messageModel.setProperty(i, "sendState", state);
            messageModel.setProperty(i, "sendNote", note);
        }
        for (var j = 0; j < S.outbox.length; j++)
            if (S.outbox[j].nonce === nonce) { S.outbox[j].state = state; S.outbox[j].sendNote = note; }
    }

    function dropFromOutbox(nonce) {
        for (var j = 0; j < S.outbox.length; j++) {
            if (S.outbox[j].nonce === nonce) { S.outbox.splice(j, 1); return; }
        }
    }

    // photo: a picture file's path (PhotoPickerPage), sent with `text` as its caption.
    function send(text, replyTo, photo) {
        text = U.trim(text);
        photo = photo || "";
        if ((text === "" && photo === "") || currentChannel === "") return false;
        var entry = { nonce: U.nonce(), channel: currentChannel, content: text, replyTo: replyTo || "",
                      photo: photo, state: "sending" };
        S.outbox.push(entry);
        appendPending(entry, "sending", "");
        if (connState === "online") deliver(entry);
        else setSendState(entry.nonce, "queued", "Waiting for connection");
        return true;
    }

    // A recording from the composer, sent as a voice message (relay) or audio file (direct).
    function sendVoice(path, secs, replyTo) {
        if (!path || currentChannel === "") return false;
        var entry = { nonce: U.nonce(), channel: currentChannel, content: "", replyTo: replyTo || "",
                      photo: "", voice: path, voiceSecs: secs, state: "sending" };
        S.outbox.push(entry);
        appendPending(entry, "sending", "");
        if (connState === "online") deliver(entry);
        else setSendState(entry.nonce, "queued", "Waiting for connection");
        return true;
    }

    function deliver(entry) {
        var gen = outboxGen;
        setSendState(entry.nonce, "sending", "");
        var body = { channel: entry.channel, content: entry.content, nonce: entry.nonce };
        if (entry.replyTo) body.reply_to = entry.replyTo;
        var answer = function (status, d) {
            if (gen !== client.outboxGen) return;    // the mode changed: this send is gone
            if (entry.photo || entry.voice) client.uploadPct = -1;
            if (d && (d.error === "bad_photo" || d.error === "bad_audio" || d.error === "no_ffmpeg")) {
                // The file itself can't be sent: retrying won't help.
                client.setSendState(entry.nonce, "failed", "Not sent: " + (d.detail || "can't send that file") + ".");
                return;
            }
            if (status === 200 && d && d.message) {
                if (entry.channel === client.currentChannel) client.appendMessages([d.message]);
                client.dropFromOutbox(entry.nonce);
                client.rateNote = "";
            } else if (status === 429) {
                var wait = d && d.retry_after ? d.retry_after : 2;
                client.rateNote = "Slow down: sending again in " + Math.ceil(wait) + " s";
                client.setSendState(entry.nonce, "waiting", "Rate limited, retrying…");
                var t = timerComponent.createObject(client, { interval: Math.ceil(wait * 1000) + 100 });
                t.triggered.connect(function () {
                    t.destroy();
                    if (gen !== client.outboxGen) return;
                    client.rateNote = "";
                    client.deliver(entry);
                });
                t.start();
            } else if (status === 0) {
                // Unknown fate. Retrying with the same nonce is safe: the relay de-duplicates.
                client.setSendState(entry.nonce, "queued", "Waiting for connection");
            } else {
                var why = d && d.detail ? d.detail : (d && d.error ? d.error : "error " + status);
                client.setSendState(entry.nonce, "failed", "Not sent: " + why + ". Tap to retry.");
            }
        };
        if (entry.voice) {
            delete body.content;
            if (direct) {
                body.path = entry.voice;
                request("POST", "/voice", body, answer, 130000);
            } else {
                relayUpload(body, entry.voice, answer, true);
            }
        } else if (!entry.photo) {
            request("POST", "/messages", body, answer, 20000);
        } else if (direct) {
            body.path = entry.photo;
            request("POST", "/upload", body, answer, 130000);
        } else {
            relayUpload(body, entry.photo, answer);
        }
    }

    // ---- photos in relay mode: native multipart POST to the relay's /upload (XHR
    // can't send binary). Direct mode does the same inside DirectBackend.
    property int uploadPct: -1           // the photo being sent, -1 = none
    function relayUpload(fields, path, cb, voice) {
        var f = {};
        for (var k in fields) if (fields.hasOwnProperty(k)) f[k] = String(fields[k]);
        var id = voice ? native.uploadVoice(relayUrl + "/voice", { "X-Relay-Key": relayKey }, f, "file", path)
                       : native.uploadPhoto(relayUrl + "/upload", { "X-Relay-Key": relayKey }, f, "file", path);
        if (!id) {
            var later = timerComponent.createObject(client, { interval: 0 });
            later.triggered.connect(function () {
                later.destroy();
                cb(0, voice ? { error: "bad_audio", detail: "couldn't read the recording, or the relay address isn't https" }
                            : { error: "bad_photo", detail: "sending photos needs the relay's https address" });
            });
            later.start();
            return;
        }
        var entry = { cb: cb, guard: timerComponent.createObject(client, { interval: 130000 }) };
        entry.guard.triggered.connect(function () {
            entry.guard.destroy();
            if (Pending.uploads[id] !== entry) return;
            delete Pending.uploads[id];
            native.httpAbort(id);
            cb(0, null);
        });
        entry.guard.start();
        Pending.uploads[id] = entry;
    }

    Connections {
        target: native
        onHttpDone: {
            var entry = Pending.uploads[id];
            if (!entry) return;                  // not ours (DirectBackend's)
            delete Pending.uploads[id];
            entry.guard.stop();
            entry.guard.destroy();
            var data = null;
            try { data = JSON.parse(body); } catch (e) { data = null; }
            entry.cb(status, data);
        }
        onUploadProgress: if (total > 0) client.uploadPct = Math.floor(sent * 100 / total)
        onDownloadDone: {
            if (id !== client.voiceDownload) return;
            client.voiceDownload = 0;
            if (path === "" || !voiceLoader.item) {
                client.stopVoice();
                client.notice("Couldn't load the voice message.");
                return;
            }
            client.voiceState = "playing";
            voiceLoader.item.play(U.fileUrl(path));
        }
        onGalleryReady: {
            client.galleryScanning = false;
            galleryModel.clear();
            for (var i = 0; i < paths.length; i++) galleryModel.append({ path: String(paths[i]) });
        }
    }

    // ---- your own messages and reactions. done(ok, why) runs only if nothing changed
    // connection meanwhile; Discord's echo (an edit/del event) updates every view.
    function messageAction(path, body, done) {
        var conn = connectionId;
        request("POST", path, body, function (status, d) {
            if (conn !== client.connectionId) return;
            if (status === 200) return done(true, d);
            var why = status === 0 ? (direct ? "Can't reach Discord" : "Can't reach the relay")
                    : status === 429 ? "Too fast: wait a moment"
                    : d && d.detail ? d.detail : (d && d.error ? d.error : "error " + status);
            done(false, why);
        }, 20000);
    }

    function react(cid, mid, key, on) {
        messageAction("/react", { channel: cid, message: mid, emoji: key, on: on }, function (ok, why) {
            if (!ok) client.notice("Couldn't react: " + why + ".");
            else if (on) noteEmoji(key, S.channels[cid] ? S.channels[cid].guild : "");
        });
    }

    // The emoji you react with, counted per account so the reaction bar can offer your
    // favourites (ChatPage.rankEmoji). Kept in settings; at most 40 entries.
    function emojiUses() {
        if (S.emojiUse === null || S.emojiUseFor !== meId) {
            var uses = {};
            try { if (meId !== "") uses = JSON.parse(setting("emojiUse." + meId, "{}")); } catch (e) { uses = {}; }
            S.emojiUse = uses && typeof uses === "object" ? uses : {};
            S.emojiUseFor = meId;
        }
        return S.emojiUse;
    }
    function noteEmoji(key, gid) {
        if (meId === "" || !key) return;
        EB.noteUse(emojiUses(), String(key), gid, new Date().getTime(), 40);
        setSetting("emojiUse." + meId, JSON.stringify(S.emojiUse));
    }

    // Discord's own forward. One tap, one forward: a nonce keeps a resent request from
    // posting twice, and the relay counts it against the send limit.
    function forward(cid, mid, to, done) {
        var conn = connectionId;
        request("POST", "/forward", { channel: cid, message: mid, to: to, nonce: U.nonce() }, function (status, d) {
            if (conn !== client.connectionId) return;
            var ok = status === 200;
            // No answer: it may have gone through. Say so, so a second tap is a choice.
            if (status === 0) client.notice("No answer: check the chat before forwarding again.");
            else if (!ok) client.notice("Not forwarded: " + (status === 429 ? "Too fast: wait a moment"
                                         : d && d.detail ? d.detail : (d && d.error ? d.error : "error " + status)) + ".");
            if (done) done(ok);
        }, 20000);
    }

    // Where Forward can send to: recent DMs first, then this server's channels, never the
    // message's own channel. A decision point: change the order or the caps here.
    function forwardTargets(fromCid) {
        var out = [], i, c;
        var dms = S.order[dmGuild] || [];
        for (i = 0; i < dms.length && out.length < 15; i++) {
            c = S.channels[dms[i]];
            if (c && c.id !== fromCid) out.push({ cid: c.id, name: (c.kind === "dm" ? "@" : "") + c.name });
        }
        var here = currentGuild !== dmGuild ? (S.order[currentGuild] || []) : [];
        for (i = 0; i < here.length && out.length < 60; i++) {
            c = S.channels[here[i]];
            if (c && c.id !== fromCid) out.push({ cid: c.id, name: "#" + c.name });
        }
        return out;
    }

    function editMessage(cid, mid, text, done) {
        messageAction("/edit", { channel: cid, message: mid, content: text }, function (ok, d) {
            if (ok && d && d.message) {
                client.updateCached(cid, d.message);
                if (cid === client.currentChannel) client.applyEdit(d.message);
            } else if (!ok) client.notice("Not edited: " + d + ".");
            if (done) done(ok);
        });
    }

    function deleteMessage(cid, mid) {
        messageAction("/delete", { channel: cid, message: mid }, function (ok, why) {
            if (!ok) return client.notice("Not deleted: " + why + ".");
            client.removeCached(cid, mid);
            if (cid === client.currentChannel) client.removeMessage(mid);
        });
    }

    // ---- status, mentions inbox, pins ------------------------------------------
    function confirmStatus(st) {
        if (!/^(online|idle|dnd|invisible)$/.test(st || "")) return;
        statusRevision++;
        confirmedStatus = st;
        myStatus = st;
    }

    function setStatus(st) {
        if (statusPending || st === myStatus) return;
        statusPending = true;
        var revision = statusRevision, req = ++statusRequest;
        myStatus = st;
        messageAction("/status", { status: st }, function (ok, result) {
            if (req !== client.statusRequest) return;
            // A presence event (or sign-out) may have superseded this selection.
            if (revision === client.statusRevision && ok) client.confirmStatus(result.status);
            client.statusPending = false;
            client.myStatus = client.confirmedStatus;
            if (!ok) client.notice("Status not changed: " + result + ".");
        });
    }

    function loadMentions(more, hops) {
        if (more && (mentionsLoading || !mentionsMore)) return;
        var gen = ++mentionsGen, conn = connectionId;
        var before = more ? mentionsNext : "";
        mentionsLoading = true;
        mentionsFailed = false;
        request("GET", "/mentions?limit=25" + (before !== "" ? "&before=" + before : ""), null, function (status, d) {
            if (gen !== client.mentionsGen || conn !== client.connectionId) return;
            client.mentionsLoading = false;
            if (status !== 200 || !d || !d.messages) {
                client.mentionsFailed = true;
                return;
            }
            if (!more) mentionModel.clear();
            for (var i = 0; i < d.messages.length; i++) {
                var m = d.messages[i];
                var it = U.toItem(m);
                it.cid = String(m.channel);
                it.where = String(m.where || "");
                mentionModel.append(it);
            }
            client.mentionsNext = d.next ? String(d.next)
                                : (mentionModel.count > 0 ? mentionModel.get(mentionModel.count - 1).mid : "");
            client.mentionsMore = !!d.more && client.mentionsNext !== "";
            client.mentionsLoaded = true;
            // A page of only hidden-channel pings showed nothing: look a little further.
            if (d.messages.length === 0 && client.mentionsMore && (hops || 0) < 3)
                client.loadMentions(true, (hops || 0) + 1);
        }, 20000);
    }

    function loadPins(cid) {
        var gen = ++pinsGen, conn = connectionId;
        if (cid !== pinsChannel) pinModel.clear();
        pinsChannel = cid;
        pinsLoading = true;
        pinsFailed = false;
        request("GET", "/pins?channel=" + cid, null, function (status, d) {
            if (gen !== client.pinsGen || conn !== client.connectionId) return;
            client.pinsLoading = false;
            if (status !== 200 || !d || !d.messages) {
                client.pinsFailed = true;
                return;
            }
            pinModel.clear();
            var lastDay = "";
            for (var i = 0; i < d.messages.length; i++) {
                var it = U.toItem(d.messages[i]);
                // Pins span months: a date heading wherever the day changes.
                var day = U.dayLabel(it.ts);
                it.day = day !== lastDay ? day : "";
                lastDay = day;
                pinModel.append(it);
            }
        }, 20000);
    }

    // React picker: the server's own emoji, fetched once per server per session.
    // done(list) gets [] in DMs and null if the fetch failed.
    function loadEmojis(cid, done) {
        var ch = S.channels[cid];
        var gid = ch ? ch.guild : "";
        if (gid !== "" && S.emojis[gid]) { done(S.emojis[gid]); return; }
        var conn = connectionId, gen = emojiGen;
        request("GET", "/emojis?channel=" + cid, null, function (status, d) {
            if (conn !== client.connectionId || gen !== client.emojiGen) return;
            if (status !== 200 || !d || !d.emojis) { done(null); return; }
            if (gid !== "") S.emojis[gid] = d.emojis;
            done(d.emojis);
        }, 20000);
    }

    function retry(nonce) {
        for (var j = 0; j < S.outbox.length; j++)
            if (S.outbox[j].nonce === nonce) { deliver(S.outbox[j]); return; }
    }

    function discard(nonce) {
        dropFromOutbox(nonce);
        var i = indexOfNonce(nonce);
        if (i >= 0) messageModel.remove(i);
    }

    function flushOutbox() {
        for (var j = 0; j < S.outbox.length; j++)
            if (S.outbox[j].state === "queued") deliver(S.outbox[j]);
    }

    // Typing indicator for others: at most one POST per 8 s while composing.
    // (Timestamps stay in JS: qreal is a 32-bit float on Symbian/ARM and would mangle ms values.)
    function composing() {
        var now = new Date().getTime();
        if (now - S.lastTypingSent < 8000 || currentChannel === "" || connState !== "online") return;
        S.lastTypingSent = now;
        request("POST", "/typing", { channel: currentChannel }, function () {}, 10000);
    }

    function draft(cid) { return S.drafts[cid] || ""; }
    function setDraft(cid, text) {
        if (cid === "") return;
        text = String(text);
        if (text.length > 4000) text = text.substring(0, 4000);
        delete S.drafts[cid];
        S.drafts[cid] = text;
        saveDrafts();
    }
    // Keep the most recent 30 non-empty drafts; the settings DB is small and shared.
    function saveDrafts() {
        var out = {}, keys = [];
        for (var k in S.drafts) {
            if (S.drafts[k]) keys.push(k);
        }
        for (var i = Math.max(0, keys.length - 30); i < keys.length; i++)
            out[keys[i]] = S.drafts[keys[i]];
        setSetting("drafts", JSON.stringify(out));
    }
}
