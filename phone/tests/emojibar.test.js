// Tests for phone/qml/js/emojibar.js (the reaction bar's pictures and emoji counts).
//
//   node --test phone/tests/

"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const ROOT = path.resolve(__dirname, "..", "..");
const lib = (f) => fs.readFileSync(path.join(ROOT, "phone/qml/js", f), "utf8").replace(/^\.pragma library/m, "");

function load() {
    const eb = vm.createContext({});
    vm.runInContext(lib("emojibar.js"), eb);
    const ep = vm.createContext({});
    vm.runInContext(lib("emojipics.js"), ep);
    return { eb, ep };
}

test("twemoji names: FE0F dropped unless the emoji is a ZWJ sequence", () => {
    const { eb } = load();
    assert.equal(eb.twemojiName("👍"), "1f44d");                 // 👍
    assert.equal(eb.twemojiName("❤️"), "2764");                  // ❤️
    assert.equal(eb.twemojiName("❤"), "2764");                        // ❤ without the selector
    assert.equal(eb.twemojiName("❤️‍🔥"), "2764-fe0f-200d-1f525");  // ❤️‍🔥
    assert.equal(eb.twemojiName("👍🏽"), "1f44d-1f3fd");   // 👍🏽
});

test("every bundled picture exists, and is listed in the .qrc", () => {
    const { ep } = load();
    const qrc = fs.readFileSync(path.join(ROOT, "phone/symbiscord.qrc"), "utf8");
    const names = ep.BUNDLED.split("|");
    assert.ok(names.length >= 100);
    for (const n of names) {
        assert.ok(fs.existsSync(path.join(ROOT, "phone/qml/emoji", n + ".png")), n);
        assert.ok(qrc.includes("<file>qml/emoji/" + n + ".png</file>"), n);
    }
    assert.ok(qrc.includes("<file>qml/js/emojibar.js</file>") && qrc.includes("<file>qml/js/emojipics.js</file>"));
});

test("the bar's default reactions are all bundled", () => {
    const { eb, ep } = load();
    const chat = fs.readFileSync(path.join(ROOT, "phone/qml/ChatPage.qml"), "utf8");
    const block = /property variant quickReactions: \[([\s\S]*?)\n    \]/.exec(chat)[1];
    const keys = [...block.matchAll(/\["((?:\\u[0-9A-F]{4})+)"/g)].map((m) => JSON.parse('"' + m[1] + '"'));
    assert.ok(keys.length >= 5);
    for (const k of keys) assert.ok(eb.picture(k, ep.BUNDLED, ep.BASE, 32).local, k);
});

test("pictures: bundled, fetched Twemoji, server emoji", () => {
    const { eb, ep } = load();
    assert.deepEqual({ ...eb.picture("👍", ep.BUNDLED, ep.BASE, 32) }, { local: "emoji/1f44d.png" });

    // Not bundled: the same Twemoji release through /media, a URL the relay allows.
    const far = eb.picture("🦑", ep.BUNDLED, ep.BASE, 32);     // 🦑
    const u = decodeURIComponent(far.media.split("&u=")[1]);
    assert.equal(far.media.split("&u=")[0], "/media?s=32");
    assert.equal(u, ep.BASE + "1f991.png");
    const media = fs.readFileSync(path.join(ROOT, "relay/symrelay/media.py"), "utf8");
    const re = new RegExp("^" + /TWEMOJI_RE = re\.compile\(r"(.*)"\)/.exec(media)[1] + "$");
    assert.ok(re.test(u), "relay must allow " + u);
    const cpp = fs.readFileSync(path.join(ROOT, "phone/native/imageprovider.cpp"), "utf8");
    assert.ok(cpp.includes("twemoji@" + /twemoji@([\d.]+)/.exec(ep.BASE)[1].replace(/\./g, "\\\\.")), "image provider must allow the same release");

    // A server's own emoji (animated ones too): its still from Discord's CDN.
    const custom = eb.picture("partyblob:123456789012345678", ep.BUNDLED, ep.BASE, 32);
    assert.equal(decodeURIComponent(custom.media.split("&u=")[1]), "https://cdn.discordapp.com/emojis/123456789012345678.png");
});

test("emoji uses: counted, server emoji remember their server, the least used drop out", () => {
    const { eb } = load();
    const uses = {};
    eb.noteUse(uses, "👍", "0", 1000, 3);
    eb.noteUse(uses, "👍", "0", 2000, 3);
    eb.noteUse(uses, "blob:42", "777", 3000, 3);
    assert.equal(uses["👍"].n, 2);
    assert.equal(uses["👍"].t, 2000);
    assert.equal(uses["👍"].g, undefined);
    assert.equal(uses["blob:42"].g, "777");
    eb.noteUse(uses, "a", "0", 4000, 3);
    eb.noteUse(uses, "b", "0", 5000, 3);     // over 3: the least used, oldest first, goes
    assert.deepEqual(Object.keys(uses).sort(), ["a", "b", "👍"].sort());
});

test("which reactions are yours", () => {
    const { eb } = load();
    const json = JSON.stringify([{ key: "👍", n: 2, me: true }, { key: "x:1", n: 1, me: false }]);
    assert.deepEqual({ ...eb.mine(json) }, { "👍": true });
    assert.deepEqual({ ...eb.mine("") }, {});
    assert.deepEqual({ ...eb.mine("{bad") }, {});
});

test("a server emoji is matched by its id, so a rename keeps it ringed", () => {
    const { eb } = load();
    const json = JSON.stringify([{ key: "newname:42", n: 1, me: true }, { key: "👍", n: 1, me: true }]);
    const have = eb.mine(json);
    assert.equal(have[eb.reactionId("oldname:42")], true);
    assert.equal(have[eb.reactionId("👍")], true);
    assert.equal(have[eb.reactionId("other:43")], undefined);
    assert.equal(eb.reactionId("❤️"), "❤️");      // emoji keys are unchanged
});
