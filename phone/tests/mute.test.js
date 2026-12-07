// Phone-only mute (phone/qml/js/mute.js): parsing the saved setting, toggling, and
// the default ping policy. Run with `node --test phone/tests/`.
"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

// `.pragma library` is a QML directive, not JavaScript: drop it before running in Node.
const SRC = fs.readFileSync(path.join(__dirname, "..", "qml", "js", "mute.js"), "utf8")
    .replace(/^\.pragma library\s*$/m, "");

function load() {
    const ctx = vm.createContext({});
    vm.runInContext(SRC, ctx);
    return ctx;
}

const plain = (o) => JSON.parse(JSON.stringify(o));

test("parse keeps only Discord ids marked 1", () => {
    const M = load();
    assert.deepEqual(plain(M.parse('{"123":1,"456":1}')), { 123: 1, 456: 1 });
    assert.deepEqual(plain(M.parse('{"123":1,"abc":1,"789":true,"0x1":1}')), { 123: 1 });
});

test("parse treats a broken setting as nothing muted", () => {
    const M = load();
    for (const bad of ["", null, undefined, "not json", "[1,2]", "42", "null", '"x"']) {
        assert.deepEqual(plain(M.parse(bad)), {}, String(bad));
    }
});

test("parse caps a huge setting", () => {
    const M = load();
    const big = {};
    for (let i = 1; i <= 2000; i++) big[String(i)] = 1;
    assert.equal(Object.keys(plain(M.parse(JSON.stringify(big)))).length, M.MAX);
});

test("set, has and serialize round-trip", () => {
    const M = load();
    const map = M.parse("");
    assert.equal(M.set(map, "1100000000000000001", true), true);
    assert.equal(M.has(map, "1100000000000000001"), true);
    assert.equal(M.has(map, "2"), false);
    assert.equal(M.has(map, ""), false);
    assert.deepEqual(plain(M.parse(M.serialize(map))), { "1100000000000000001": 1 });
    M.set(map, "1100000000000000001", false);
    assert.equal(M.has(map, "1100000000000000001"), false);
    assert.equal(M.serialize(map), "{}");
});

test("set refuses things that aren't ids", () => {
    const M = load();
    const map = {};
    for (const bad of ["", "abc", "12a", "-1", "123456789012345678901", null, undefined]) {
        assert.equal(M.set(map, bad, true), false, String(bad));
    }
    assert.deepEqual(plain(map), {});
});

test("has ignores inherited names", () => {
    const M = load();
    assert.equal(M.has({}, "constructor"), false);
    assert.equal(M.has({}, "hasOwnProperty"), false);
});

test("default policy: muted is silent, a muted server never silences a DM", () => {
    const M = load();
    assert.equal(M.pingAllowed(false, false, true), true);    // DM
    assert.equal(M.pingAllowed(true, false, true), false);    // muted DM
    assert.equal(M.pingAllowed(false, true, true), true);     // DMs have no server
    assert.equal(M.pingAllowed(false, false, false), true);   // @you in a server
    assert.equal(M.pingAllowed(true, false, false), false);   // muted channel
    assert.equal(M.pingAllowed(false, true, false), false);   // muted server
});
