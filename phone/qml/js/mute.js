.pragma library
// Phone-only mute: a DM, a channel or a whole server can be muted on this phone.
// Saved in the app's settings as JSON ({"<id>": 1, ...}); ids stay strings (never a
// QML `real`). Nothing here talks to Discord: muting in the official app does not
// show up here, and muting here does not change the official app.
//
// Written in ES3-ish JavaScript for Qt 4's JavaScriptCore, and loaded by
// phone/tests/mute.test.js in Node.

var MAX = 500;   // more ids than anyone mutes; keeps a corrupt or huge setting small

// Settings text -> {id: 1}. Anything unexpected becomes "nothing muted".
function parse(text) {
    var out = {};
    if (!text) return out;
    var m;
    try { m = JSON.parse(text); } catch (e) { return out; }
    if (!m || typeof m !== "object" || m instanceof Array) return out;
    var n = 0;
    for (var k in m) {
        if (!m.hasOwnProperty(k) || m[k] !== 1 || !/^[0-9]{1,20}$/.test(k)) continue;
        out[k] = 1;
        if (++n >= MAX) break;
    }
    return out;
}

function serialize(map) {
    var out = {};
    var n = 0;
    for (var k in map) {
        if (!map.hasOwnProperty(k) || map[k] !== 1) continue;
        out[k] = 1;
        if (++n >= MAX) break;
    }
    return JSON.stringify(out);
}

// Mute or unmute one id in place. Returns false for an id that isn't a Discord id.
function set(map, id, on) {
    id = String(id || "");
    if (!/^[0-9]{1,20}$/.test(id)) return false;
    if (on) map[id] = 1;
    else delete map[id];
    return true;
}

function has(map, id) {
    id = String(id || "");
    return id !== "" && map.hasOwnProperty(id) && map[id] === 1;
}

// DECISION POINT (yours): should this ping make a sound, a buzz and a pop-up?
//
// A ping is any message in a DM, or an @you in a server (see highlight.py).
//   channelMuted: you muted this DM or channel
//   guildMuted:   you muted the whole server (always false for DMs)
//   isDm:         a DM or group DM
//
// Default: muted means silent, even for an @you. Discord itself lets an @you through
// a muted *server*. On this phone, server pings are only ever @you, so copying that
// would make muting a server do nothing. If you want Discord's way anyway, return
// `!channelMuted` for server pings.
// Either way the mention still counts on the badges and shows in the Mentions tab.
function pingAllowed(channelMuted, guildMuted, isDm) {
    if (channelMuted) return false;
    if (!isDm && guildMuted) return false;
    return true;
}
