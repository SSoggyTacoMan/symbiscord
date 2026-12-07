// Run the JavaScript in QML methods with small stand-ins for Qt models and services.
// This exercises behavior on the host; it does not load the QML components.
"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const read = (file) => fs.readFileSync(path.join(__dirname, "../qml", file), "utf8");
const lib = (file) => {
    const ctx = vm.createContext({});
    vm.runInContext(read("js/" + file).replace(/^\.pragma library/m, ""), ctx, { filename: file });
    return ctx;
};
const plain = (value) => JSON.parse(JSON.stringify(value));

function methods(file, names, globals) {
    const source = read(file);
    const ctx = vm.createContext(globals);
    // Top-level methods follow the four-space QML indentation, including their closing brace.
    for (const name of names.split(" ")) {
        const method = source.match(new RegExp("^    function " + name + "\\([^\\n]*?\\)(?: \\{[^\\n]*?\\}$| \\{[\\s\\S]*?^    \\})", "m"));
        assert.ok(method, file + ": missing method " + name);
        vm.runInContext(method[0], ctx, { filename: file });
    }
    return ctx;
}

function listModel() {
    const rows = [];
    return {
        rows,
        get count() { return rows.length; },
        get: (i) => rows[i],
        append: (row) => rows.push(row),
        insert: (i, row) => rows.splice(i, 0, row),
        move: (from, to, count) => rows.splice(to, 0, ...rows.splice(from, count)),
        setProperty: (i, key, value) => { rows[i][key] = value; },
        remove: (i) => rows.splice(i, 1),
        clear: () => { rows.length = 0; },
    };
}

const DAY = 86400000;
const NOW = Date.UTC(2026, 0, 20);
const ACCOUNT = "1100000000000000001";
const OTHER = "1100000000000000002";

function clientFixture(initialSettings = {}) {
    const settings = new Map(Object.entries(initialSettings));
    const pings = [];
    const S = lib("state.js");
    const chatModel = listModel();
    const ctx = methods("Client.qml",
        "chatOpens noteChatOpen rankChats guildOf chatRow syncChats prefixFor " +
        "handleEvents applyUnread dmTotals updateDmRow moveDmToTop guildTotals " +
        "loadSettings isMuted channelMuted setMuted clearMutes pingAllowedIn react emojiUses noteEmoji", {
            S, chatModel, dmModel: listModel(), guildModel: listModel(), channelModel: listModel(),
            Mute: lib("mute.js"), EB: lib("emojibar.js"),
            dmGuild: "0", meId: ACCOUNT, muteRev: 0, chatsDirty: false,
            chatOpenDays: 7, chatOpensMax: 6,
            Date: class extends Date { constructor() { super(NOW); } },
            setting: (key, fallback) => settings.get(key) ?? fallback,
            setSetting: (key, value) => settings.set(key, value),
            ping: (...args) => pings.push(args),
        });
    return { ctx, S, settings, chatModel, pings };
}

const unread = (channel, count, mentions, extra = {}) => ({
    type: "unread", channel, unread: count, mentions, has_unread: count > 0, ...extra,
});

test("Chats includes all DMs, recent server opens and mentions, in priority order", () => {
    const { ctx, S, chatModel } = clientFixture({
        ["chatOpens." + ACCOUNT]: JSON.stringify({ edge: NOW - 7 * DAY, expired: NOW - 7 * DAY - 1, recent: NOW - DAY }),
    });
    S.guilds = [{ id: "server", name: "Workshop", icon: "server-icon" }];
    S.order = { 0: ["dm-second", "dm-first", "missing"] };
    S.channels = {
        "dm-first": { guild: "0", name: "Kai", kind: "dm", icon: "dm-icon" },
        "dm-second": { guild: "0", name: "Group", kind: "group" },
        edge: { guild: "server", name: "edge", kind: "text" },
        expired: { guild: "server", name: "expired", kind: "text" },
        recent: { guild: "server", name: "recent", kind: "text" },
        idle: { guild: "server", name: "idle", kind: "text" },
        mentioned: { guild: "server", name: "help", kind: "text" },
    };
    S.unread = { mentioned: unread("mentioned", 1, 1), edge: unread("edge", 2, 0), idle: unread("idle", 4, 0) };

    ctx.syncChats();

    assert.deepEqual(chatModel.rows.map((row) => row.cid), ["mentioned", "edge", "recent", "dm-second", "dm-first"]);
    assert.deepEqual(plain(chatModel.rows[0]), {
        cid: "mentioned", name: "#help", sub: "Workshop", icon: "server-icon",
        unread: 1, mentions: 1, hasUnread: true,
    });
    assert.deepEqual(plain(chatModel.rows.at(-1)), {
        cid: "dm-first", name: "Kai", sub: "", icon: "dm-icon",
        unread: 0, mentions: 0, hasUnread: false,
    });
});

test("a DM activity event moves its row; clearing the only reason for a server row removes it", () => {
    const { ctx, S, chatModel } = clientFixture();
    S.order = { 0: ["a", "b"] };
    S.channels = {
        a: { guild: "0", name: "A", kind: "dm" },
        b: { guild: "0", name: "B", kind: "dm" },
        help: { guild: "server", name: "Help", kind: "text" },
    };
    ctx.syncChats();
    const rowB = chatModel.rows[1];
    ctx.handleEvents([unread("b", 0, 0, { activity: true }), unread("help", 1, 1)]);
    assert.deepEqual(chatModel.rows.map((row) => row.cid), ["help", "b", "a"]);
    assert.equal(chatModel.rows[1], rowB);

    ctx.handleEvents([unread("help", 0, 0), unread("a", 2, 0)]);
    assert.deepEqual(chatModel.rows.map((row) => row.cid), ["a", "b"]);
    assert.equal(chatModel.rows[0].unread, 2);
    assert.equal(chatModel.rows[0].hasUnread, true);
    assert.equal(chatModel.rows[1], rowB);
});

test("opening channels prunes old and missing entries, caps history and keeps it per account", () => {
    const existing = Object.fromEntries(Array.from({ length: 6 }, (_, i) => ["c" + i, NOW - (i + 1) * DAY]));
    const { ctx, S, settings, chatModel } = clientFixture({
        ["chatOpens." + ACCOUNT]: JSON.stringify({ ...existing, expired: NOW - 8 * DAY, missing: NOW - 1 }),
        ["chatOpens." + OTHER]: "{broken",
    });
    for (const cid of [...Object.keys(existing), "new", "expired"]) {
        S.channels[cid] = { guild: "server", name: cid, kind: "text" };
    }
    S.channels.dm = { guild: "0", name: "DM", kind: "dm" };
    S.order = { 0: ["dm"] };

    ctx.noteChatOpen("new");
    const saved = settings.get("chatOpens." + ACCOUNT);
    assert.deepEqual(JSON.parse(saved), { new: NOW, c0: existing.c0, c1: existing.c1, c2: existing.c2,
        c3: existing.c3, c4: existing.c4 });
    ctx.noteChatOpen("dm");
    assert.equal(settings.get("chatOpens." + ACCOUNT), saved);
    assert.equal(chatModel.rows[0].cid, "dm");

    ctx.meId = OTHER;
    ctx.syncChats();
    assert.deepEqual(chatModel.rows.map((row) => row.cid), ["dm"]);
    ctx.meId = ACCOUNT;
    ctx.syncChats();
    assert.equal(chatModel.count, 7);
});

test("server and channel mutes survive settings reload and silence pings without clearing mentions", () => {
    const { ctx, S, settings, chatModel, pings } = clientFixture({ muted: '{"10":1}' });
    ctx.native = { setRelayUrl() {}, setRelayUploadTarget() {} };
    S.channels = {
        "11": { guild: "10", name: "help", kind: "text" },
        "12": { guild: "0", name: "Kai", kind: "dm" },
    };
    S.order = { 0: ["12"] };
    ctx.loadSettings();
    assert.equal(ctx.channelMuted("11"), true);
    assert.equal(ctx.isMuted("11"), false);
    assert.equal(ctx.channelMuted("12"), false);

    const ping = { author: "Kai", text: "Hello", channel_name: "help" };
    ctx.handleEvents([unread("11", 1, 1, { ping }), unread("12", 1, 1, { ping: { ...ping, channel_name: "Kai" } })]);
    assert.deepEqual(pings, [["Kai", "Hello", "Kai", "12"]]);
    assert.equal(chatModel.rows.find((row) => row.cid === "11").mentions, 1);

    ctx.setMuted("10", false);
    ctx.setMuted("11", true);
    assert.deepEqual(JSON.parse(settings.get("muted")), { 11: 1 });
    ctx.handleEvents([unread("11", 2, 2, { ping })]);
    assert.equal(pings.length, 1);

    ctx.clearMutes();
    ctx.loadSettings();
    assert.equal(ctx.channelMuted("11"), false);
    ctx.handleEvents([unread("11", 3, 3, { ping })]);
    assert.deepEqual(pings.at(-1), ["Kai", "Hello", "#help", "11"]);
});

test("reaction bar ranks by frequency then recency, fills with defaults and filters foreign server emoji", () => {
    const barModel = listModel();
    const media = [];
    const client = {
        currentGuild: "10",
        emojiUses: () => ({
            "blob:11": { n: 99, t: NOW, g: "20" },
            "blob:12": { n: 8, t: NOW - DAY, g: "10" },
            "🦑": { n: 8, t: NOW },
            "❤": { n: 2, t: NOW },
        }),
        mediaUrl: (url) => { media.push(url); return "proxied:" + url; },
    };
    const page = { client };
    const ctx = methods("ChatPage.qml", "rankEmoji emojiSource fillReactBar", {
        EB: lib("emojibar.js"), EP: lib("emojipics.js"), client, page, barModel,
        quickReactions: [["❤️"], ["👍"], ["😂"], ["😮"]],
    });
    ctx.fillReactBar(JSON.stringify([{ key: "🦑", me: true }, { key: "👍", me: false }]));

    assert.deepEqual(barModel.rows.map(({ key, picked }) => [key, picked]),
        [["🦑", true], ["blob:12", false], ["❤", false], ["👍", false], ["😂", false]]);
    assert.ok(barModel.rows[0].src.startsWith("proxied:/media?"));
    assert.equal(barModel.rows[2].src, "emoji/2764.png");
    assert.equal(media.length, 2);

    ctx.fillReactBar(null); // Menu opened for an unsent message.
    assert.equal(barModel.count, 0);
    ctx.fillReactBar("{broken");
    assert.equal(barModel.count, 5);
    assert.ok(barModel.rows.every((row) => !row.picked));
});

test("tapping a reaction adds or removes it, but a menu from another chat cannot react", () => {
    const calls = [];
    const msgMenu = { cid: "10", mid: "42", close: () => calls.push("close") };
    const page = {
        client: { currentChannel: "10", react: (...args) => calls.push(args) },
        app: { tap: () => calls.push("tap") },
    };
    const ctx = methods("ChatPage.qml", "reactFromBar", { page, msgMenu });
    ctx.reactFromBar("👍", false);
    ctx.reactFromBar("👍", true);
    page.client.currentChannel = "20";
    ctx.reactFromBar("👍", false);

    assert.deepEqual(calls, ["close", ["10", "42", "👍", true], "tap",
        "close", ["10", "42", "👍", false], "tap", "close"]);
});

test("only successful reaction additions affect favorites, and favorites follow the account", () => {
    const { ctx, S, settings } = clientFixture();
    S.channels["11"] = { guild: "10" };
    let succeed = true;
    const notices = [];
    const requests = [];
    ctx.client = { notice: (message) => notices.push(message) };
    ctx.messageAction = (route, data, done) => { requests.push([route, plain(data)]); done(succeed, "offline"); };

    ctx.react("11", "12", "blob:13", true);
    ctx.react("11", "12", "blob:13", false);
    succeed = false;
    ctx.react("11", "12", "👍", true);
    assert.deepEqual(requests[0], ["/react", { channel: "11", message: "12", emoji: "blob:13", on: true }]);
    assert.deepEqual(JSON.parse(settings.get("emojiUse." + ACCOUNT)), { "blob:13": { n: 1, t: NOW, g: "10" } });
    assert.equal(notices.length, 1);

    ctx.meId = OTHER;
    assert.deepEqual(plain(ctx.emojiUses()), {});
    ctx.noteEmoji("👍", "10");
    ctx.meId = "";
    ctx.noteEmoji("😂", "10");
    assert.equal(settings.has("emojiUse."), false);
    ctx.meId = ACCOUNT;
    assert.deepEqual(Object.keys(ctx.emojiUses()), ["blob:13"]);
});

test("mention alerts follow the profile and app visibility, with a fallback when profile loading fails", () => {
    const calls = [];
    const DeviceInfo = { SilentProfile: 1, VibProfile: 2 };
    const info = { currentProfile: DeviceInfo.SilentProfile };
    const profile = { status: "ready", item: methods("Profile.qml", "toneAllowed", { info, DeviceInfo }) };
    const Qt = { application: { active: true } };
    const pageStack = { currentPage: { objectName: "chat" } };
    const client = { currentChannel: "10", viewerAtBottom: false };
    const ctx = methods("main.qml", "mentioned", {
        profile, Qt, pageStack, client, Loader: { Ready: "ready" },
        sound: { status: "ready", item: { ping: () => calls.push("sound") } },
        buzz: () => calls.push("buzz"), tap: () => calls.push("tap"),
        toast: (message) => calls.push(["banner", message]),
        native: { systemNotify: (...args) => calls.push(["system", ...args]) },
    });

    ctx.mentioned("Kai", "Hello", "#help", "10");
    assert.deepEqual(calls.splice(0), ["buzz", ["banner", "Kai in #help: Hello"]]);

    Qt.application.active = false;
    client.viewerAtBottom = true;
    info.currentProfile = DeviceInfo.VibProfile;
    ctx.mentioned("Kai", "Hello", "Kai", "10");
    assert.deepEqual(calls.splice(0), ["buzz", ["system", "Kai", "Hello", "10"]]);

    info.currentProfile = 99;
    ctx.mentioned("Kai", "Hello", "Study group", "10");
    assert.deepEqual(calls.splice(0), ["sound", "buzz", ["system", "Kai in Study group", "Hello", "10"]]);

    profile.status = "error";
    profile.item = null;
    Qt.application.active = true;
    ctx.mentioned("Kai", "Hello", "#help", "20");
    assert.deepEqual(calls.splice(0), ["sound", "buzz", ["banner", "Kai in #help: Hello"]]);
    ctx.mentioned("Kai", "Hello", "#help", "10");
    assert.deepEqual(calls, ["tap"]);
});

test("a tapped pop-up comes forward on that chat over Home, but never over sign-in, setup or for an unknown channel", () => {
    const calls = [];
    const stack = [{ objectName: "home" }, { objectName: "channels" }, { objectName: "chat" }];
    const pageStack = {
        get currentPage() { return stack[stack.length - 1]; },
        get depth() { return stack.length; },
        pop: () => stack.pop(),
    };
    const known = new Set(["10", "20", "30"]);
    const client = { signedIn: true, currentChannel: "10", hasChannel: (cid) => known.has(cid) };
    const ctx = methods("main.qml", "openFromPopup", {
        pageStack, client, toast: (message) => calls.push(["banner", message]),
        native: { bringToForeground: () => calls.push("front") },
        openChat: (cid) => { calls.push(["open", cid]); stack.push({ objectName: "chat" }); client.currentChannel = cid; },
    });

    ctx.openFromPopup("10");                       // already reading it: just come forward
    assert.deepEqual(calls.splice(0), ["front"]);
    assert.equal(stack.length, 3);

    ctx.openFromPopup("20");                       // another chat: Home underneath, chat on top
    assert.deepEqual(calls.splice(0), ["front", ["open", "20"]]);
    assert.deepEqual(stack.map((p) => p.objectName), ["home", "chat"]);

    stack.push({ objectName: "pins" });            // unknown channel: pages stay as they are
    ctx.openFromPopup("99");
    assert.deepEqual(calls.splice(0), ["front", ["banner", "That conversation isn't available."]]);
    assert.deepEqual(stack.map((p) => p.objectName), ["home", "chat", "pins"]);

    stack.splice(0, stack.length, { objectName: "login" });
    ctx.openFromPopup("30");
    assert.deepEqual(calls.splice(0), ["front"]);
    stack.splice(0, stack.length, { objectName: "setup" });
    ctx.openFromPopup("30");
    assert.deepEqual(calls.splice(0), ["front"]);

    stack.splice(0, stack.length, { objectName: "home" });
    client.signedIn = false;
    ctx.openFromPopup("30");
    assert.deepEqual(calls.splice(0), ["front"]);
});

test("Back on Home hides like Messaging unless backAtHome says quit", () => {
    const calls = [];
    const ctx = methods("main.qml", "backAtHome leaveHome", {
        Qt: { quit: () => calls.push("quit") },
        native: { sendToBackground: () => calls.push("hide") },
    });
    ctx.leaveHome();
    assert.deepEqual(calls.splice(0), ["hide"]);
    ctx.backAtHome = () => "quit";
    ctx.leaveHome();
    assert.deepEqual(calls, ["quit"]);
});
