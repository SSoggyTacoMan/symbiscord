// The reaction bar's pictures. Symbian fonts have no emoji, so each reaction is drawn
// from a picture: one of the ~120 bundled in qml/emoji/ (js/emojipics.js lists them),
// otherwise the same Twemoji picture fetched through /media, or a server's own emoji
// from Discord's CDN. Pure functions: phone/tests/emojibar.test.js runs them in Node.
.pragma library

var bundled = null;   // twemoji name -> true, built on first use

// Twemoji's file name for an emoji: code points in hex joined by "-", with U+FE0F
// dropped unless the emoji is a ZWJ sequence (gen_emoji_pics.py does the same).
function twemojiName(s) {
    s = String(s);
    if (s.indexOf("‍") < 0) s = s.replace(/️/g, "");
    var out = [];
    for (var i = 0; i < s.length; i++) {
        var c = s.charCodeAt(i);
        if (c >= 0xD800 && c <= 0xDBFF && i + 1 < s.length) {
            var d = s.charCodeAt(i + 1);
            if (d >= 0xDC00 && d <= 0xDFFF) {
                c = 0x10000 + ((c - 0xD800) << 10) + (d - 0xDC00);
                i++;
            }
        }
        out.push(c.toString(16));
    }
    return out.join("-");
}

// A reaction key (the emoji itself, or name:id for a server's emoji) -> where its
// picture is: {local: "emoji/<name>.png"} next to the QML, or {media: "/media?..."},
// a relay-style path for Client.mediaUrl(). Animated server emoji show their still.
// bundledList and base come from js/emojipics.js (BUNDLED, BASE).
function picture(key, bundledList, base, size) {
    key = String(key);
    var custom = /^[\w~]{1,32}:(\d{1,20})$/.exec(key);
    if (custom)
        return { media: "/media?s=" + size + "&u=" + encodeURIComponent("https://cdn.discordapp.com/emojis/" + custom[1] + ".png") };
    if (bundled === null) {
        bundled = {};
        var names = String(bundledList).split("|");
        for (var i = 0; i < names.length; i++) bundled[names[i]] = true;
    }
    var name = twemojiName(key);
    if (bundled[name]) return { local: "emoji/" + name + ".png" };
    return { media: "/media?s=" + size + "&u=" + encodeURIComponent(base + name + ".png") };
}

// What identifies a reaction: a server emoji's id (its name can change), else the emoji.
function reactionId(key) {
    key = String(key);
    var custom = /^[\w~]{1,32}:(\d{1,20})$/.exec(key);
    return custom ? "id:" + custom[1] : key;
}

// Which emoji is yours on this message: {reactionId(key): true} from the reactions JSON.
function mine(reactionsJson) {
    var out = {};
    var rs = [];
    try { rs = reactionsJson ? JSON.parse(reactionsJson) : []; } catch (e) { rs = []; }
    for (var i = 0; i < rs.length; i++)
        if (rs[i] && rs[i].me) out[reactionId(rs[i].key)] = true;
    return out;
}

// One more use of an emoji. uses: {key: {n, t, g}}: times used, last use (ms), and for a
// server's own emoji the server it belongs to (it can't be used elsewhere without Nitro).
// Keeps at most `keep` entries, dropping the least used. Returns the same object.
function noteUse(uses, key, guild, nowMs, keep) {
    var u = uses[key] || { n: 0, t: 0 };
    u.n = Math.min((u.n | 0) + 1, 100000);
    u.t = nowMs;
    if (/:\d+$/.test(key)) u.g = String(guild);
    uses[key] = u;
    var keys = [];
    for (var k in uses) keys.push(k);
    if (keys.length > keep) {
        keys.sort(function (a, b) { return (uses[a].n | 0) - (uses[b].n | 0) || (uses[a].t || 0) - (uses[b].t || 0); });
        for (var i = 0; i < keys.length - keep; i++) delete uses[keys[i]];
    }
    return uses;
}
