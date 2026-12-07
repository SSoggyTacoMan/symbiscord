.pragma library
// Direct mode: the relay, running inside the app (docs/DIRECT-MODE.md).
//
// Client.qml talks to this exactly as it talks to the relay: request(method, path,
// body, cb) with the paths and JSON shapes of docs/PROTOCOL.md. Behind it this file
// does what relay/symrelay does: a Discord gateway session as your own account,
// a message cache with read markers, the numbered event log the long-poll reads,
// the send limiter and nonce de-duplication, and the same text/HTML rendering.
// Each section names the relay module it follows; keep the two in step.
//
// Everything platform-specific comes in through init(env) (DirectBackend.qml builds
// it; the Node tests in phone/tests fake it):
//   now() ms, setTimeout(fn, ms) -> handle, clearTimeout(handle), log(text)
//   http(method, url, headers, body|null, cb(status, text, retryAfterHeader))
//   upload(url, headers, fields, fileField, path, cb(status, text, retryAfterHeader))
//            a picture file, shrunk to a JPEG, as multipart/form-data (optional)
//   gw / ra: {open(url, origin), send(text), close(code)}  (DirectSocket; events come
//            back through gwOpened/gwMessage/gwClosed and raOpened/raMessage/raClosed)
//   kvGet(k) -> string|null, kvSet(k, v|null)    (null deletes)
//   randomHex(bytes), setDiscordHeaders(map), setQrText(text)
//   crypto: {prepare(), hasKey(), publicKey(), fingerprint(), decryptB64Url(b64),
//            decryptText(b64), forget()}; prepare() finishes with cryptoDone(ok, why)
//   emoji: the emoji.js module ({LONGEST, TABLE})
//
// Written in ES3-ish JavaScript on purpose (see util.js): no let/const, arrows,
// Object.keys, Function.bind, regex lookbehind, or reserved words as property names.

var VERSION = "direct-1";

var API = "https://discord.com/api/v9";
var GATEWAY = "wss://gateway.discord.gg";
var GATEWAY_QUERY = "/?encoding=json&v=9&compress=zlib-stream";
var ORIGIN = "https://discord.com";
var RA_GATEWAY = "wss://remote-auth-gateway.discord.gg/?v=2";
var RA_TICKET = API + "/users/@me/remote-auth/login";
var QR_PREFIX = "https://discord.com/ra/";

// Browser identity. Discord expects user accounts to look like its own web client.
var CHROME = "142";
var USER_AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 " +
                 "(KHTML, like Gecko) Chrome/" + CHROME + ".0.0.0 Safari/537.36";
// Used only when the live build number can't be fetched (it is looked up once a day).
var FALLBACK_BUILD = 470000;
var CAPABILITIES = 22525;

var MAX_CONTENT = 2000;
var MAX_REACTIONS = 20;        // render.MAX_REACTIONS
var STATUSES = { online: 1, idle: 1, dnd: 1, invisible: 1 };   // core.STATUSES
var MENTIONS_MAX = 50;         // core.MENTIONS_MAX
// render.EMOJI_KEY_RE: name:id for a custom emoji, else the emoji itself (UTF-16 here).
var EMOJI_KEY_RE = /^(?:[A-Za-z0-9_~]{1,32}:\d{1,20}|[#*0-9]?[^\x00-\x7f]{1,32})$/;
var NONCE_TTL = 600000;        // ms a send nonce is remembered (core.NONCE_TTL)
var SEND_BURST = 4;            // ratelimit.TokenBucket defaults (config.py)
var SEND_INTERVAL = 1500;
var HUB_MAX = 1000;            // hub.Hub log length (the relay keeps 2000)
var KEEP_PER_CHANNEL = 150;    // store.KEEP_PER_CHANNEL is 500 on the relay
var CACHED_CHANNELS = 40;      // channels with cached messages (LRU), phone memory
var DM_GUILD = "0";
var DM_LIMIT = 40;
var READY_WAIT = 18000;        // /bootstrap waits this long for the first READY

var MENTION_COLOR = "#c9cdfb";
var CODE_COLOR = "#e8a87c";
var LINK_COLOR = "#00a8fc";
var DIM_COLOR = "#949ba4";

var P_ADMIN = 8;
var P_VIEW = 1024;
var P_HISTORY = 65536;
var P_ALL = 4294967295;

var E = null;

// ==========================================================================
// Small helpers
// ==========================================================================

function now() { return E.now(); }
function own(o, k) { return Object.prototype.hasOwnProperty.call(o, k); }
function str(v) { return v === null || v === undefined ? null : String(v); }

function later(fn) { return E.setTimeout(fn, 0); }

function BackendError(status, code, detail) {
    this.status = status;
    this.code = code;
    this.detail = detail || "";
}

function clip(text, n) { return text.length <= n ? text : text.substring(0, n); }

// ---- snowflakes: always decimal strings (64-bit; JS numbers stop at 2^53) ----

function sfCmp(a, b) {
    a = String(a); b = String(b);
    if (a.length !== b.length) return a.length < b.length ? -1 : 1;
    return a < b ? -1 : a > b ? 1 : 0;
}
function sfMax(a, b) {
    if (!a) return b || null;
    if (!b) return a;
    return sfCmp(a, b) >= 0 ? a : b;
}
function sfDec(a) {             // a - 1, for a > 0
    var d = String(a).split("");
    var i = d.length - 1;
    while (i >= 0 && d[i] === "0") { d[i] = "9"; i--; }
    if (i < 0) return "0";
    d[i] = String(d[i].charCodeAt(0) - 49);
    var s = d.join("").replace(/^0+/, "");
    return s === "" ? "0" : s;
}
function sfDiv(a, n) {          // {q, r} of a / n; q must stay below 2^53
    var q = 0, r = 0, s = String(a);
    for (var i = 0; i < s.length; i++) {
        var cur = r * 10 + (s.charCodeAt(i) - 48);
        var qd = Math.floor(cur / n);
        r = cur - qd * n;
        q = q * 10 + qd;
    }
    return { q: q, r: r };
}
function sfTime(id) {           // unix seconds the snowflake was made
    return Math.floor((sfDiv(id, 4194304).q + 1420070400000) / 1000);
}
function low32(s) {             // the low 32 bits of a decimal permission string
    var v = 0;
    s = String(s || "0");
    for (var i = 0; i < s.length; i++) v = (v * 10 + (s.charCodeAt(i) - 48)) % 4294967296;
    return v;
}
function isSnowflake(s) { return typeof s === "string" && /^\d{1,20}$/.test(s); }

// ---- UTF-8 / base64 (QML 1 has no btoa) ----

function utf8(s) {
    var out = [];
    for (var i = 0; i < s.length; i++) {
        var c = s.charCodeAt(i);
        if (c >= 0xD800 && c <= 0xDBFF && i + 1 < s.length) {
            var lo = s.charCodeAt(i + 1);
            if (lo >= 0xDC00 && lo <= 0xDFFF) {
                c = 0x10000 + ((c - 0xD800) << 10) + (lo - 0xDC00);
                i++;
            }
        }
        if (c < 0x80) out.push(c);
        else if (c < 0x800) out.push(0xC0 | (c >> 6), 0x80 | (c & 63));
        else if (c < 0x10000) out.push(0xE0 | (c >> 12), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
        else out.push(0xF0 | (c >> 18), 0x80 | ((c >> 12) & 63), 0x80 | ((c >> 6) & 63), 0x80 | (c & 63));
    }
    return out;
}
var B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
function base64(bytes, url) {
    var out = "";
    for (var i = 0; i < bytes.length; i += 3) {
        var n = (bytes[i] << 16) | ((bytes[i + 1] || 0) << 8) | (bytes[i + 2] || 0);
        out += B64.charAt(n >> 18) + B64.charAt((n >> 12) & 63);
        out += i + 1 < bytes.length ? B64.charAt((n >> 6) & 63) : (url ? "" : "=");
        out += i + 2 < bytes.length ? B64.charAt(n & 63) : (url ? "" : "=");
    }
    return url ? out.replace(/\+/g, "-").replace(/\//g, "_") : out;
}

function unbase64(s) {
    s = String(s || "").replace(/[^A-Za-z0-9+\/]/g, "");
    var out = [], acc = 0, bits = 0;
    for (var i = 0; i < s.length; i++) {
        acc = (acc << 6) | B64.indexOf(s.charAt(i));
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            out.push((acc >> bits) & 255);
            acc &= (1 << bits) - 1;
        }
    }
    return out;
}

function uuid4() {
    var h = E.randomHex(16);
    if (!/^[0-9a-f]{32}$/i.test(h)) return "";
    return h.substring(0, 8) + "-" + h.substring(8, 12) + "-4" + h.substring(13, 16) + "-" +
           "89ab".charAt(parseInt(h.charAt(16), 16) & 3) + h.substring(17, 20) + "-" + h.substring(20, 32);
}

function parseQuery(path) {
    var out = { path: path, q: {} };
    var i = path.indexOf("?");
    if (i < 0) return out;
    out.path = path.substring(0, i);
    var parts = path.substring(i + 1).split("&");
    for (var j = 0; j < parts.length; j++) {
        if (!parts[j]) continue;
        var eq = parts[j].indexOf("=");
        var k = eq < 0 ? parts[j] : parts[j].substring(0, eq);
        var v = eq < 0 ? "" : parts[j].substring(eq + 1);
        try { out.q[decodeURIComponent(k)] = decodeURIComponent(v.replace(/\+/g, " ")); } catch (e) {}
    }
    return out;
}

// ==========================================================================
// Rendering (relay/symrelay/render.py)
// ==========================================================================

var MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
function pad2(n) { return n < 10 ? "0" + n : "" + n; }

function fmtTs(unix) {          // "%d %b %Y %H:%M", local time
    var d = new Date(unix * 1000);
    if (isNaN(d.getTime())) return String(unix);
    return pad2(d.getDate()) + " " + MONTHS[d.getMonth()] + " " + d.getFullYear() + " " +
           pad2(d.getHours()) + ":" + pad2(d.getMinutes());
}

var emojiMap = null;
function emojiTable() {
    if (emojiMap) return emojiMap;
    emojiMap = {};
    var entries = E.emoji ? E.emoji.TABLE.split("|") : [];
    for (var i = 0; i < entries.length; i++) {
        var e = entries[i];
        var colon = e.indexOf(":");
        if (colon <= 0) continue;
        var cps = e.substring(0, colon).split(".");
        var key = "";
        for (var j = 0; j < cps.length; j++) {
            var cp = parseInt(cps[j], 36);
            if (cp > 0xFFFF) {
                cp -= 0x10000;
                key += String.fromCharCode(0xD800 + (cp >> 10), 0xDC00 + (cp & 0x3FF));
            } else {
                key += String.fromCharCode(cp);
            }
        }
        emojiMap[key] = e.substring(colon) + ":";
    }
    return emojiMap;
}

// Unicode emoji -> :shortcode:, longest match first (Symbian fonts have no emoji).
function demojize(s) {
    if (!/[^\x00-\x7f]/.test(s)) return s;
    var table = emojiTable();
    var longest = E.emoji ? E.emoji.LONGEST : 0;
    s = s.replace(/\uFE0F/g, "");
    var out = "", i = 0;
    while (i < s.length) {
        var c = s.charCodeAt(i);
        var hit = 0;
        if (c >= 0xA9 || s.charCodeAt(i + 1) === 0x20E3) {   // keycaps start with "#*0-9"
            for (var n = Math.min(longest, s.length - i); n > 0; n--) {
                if (own(table, s.substr(i, n))) { hit = n; break; }
            }
        }
        if (hit) {
            out += table[s.substr(i, hit)];
            i += hit;
        } else {
            out += s.charAt(i);
            i++;
        }
    }
    return out;
}

// render.emojize: :shortcode: (as demojize shows it) back to the emoji, for sending.
// The table holds emoji without U+FE0F; add it back where Discord's clients send it:
// after a lone BMP symbol (❤ → ❤️) and inside a keycap (#⃣ → #️⃣).
var shortcodeMap = null;
function emojize(s) {
    if (s.indexOf(":") < 0) return s;
    if (!shortcodeMap) {
        shortcodeMap = {};
        var t = emojiTable(), k;
        for (k in t) if (own(t, k) && !own(shortcodeMap, t[k])) shortcodeMap[t[k]] = k;
    }
    return s.replace(/:[^:\s]{1,80}:/g, function (code) {
        if (!own(shortcodeMap, code)) return code;
        var e = shortcodeMap[code];
        if (e.length === 2 && e.charCodeAt(1) === 0x20E3) return e.charAt(0) + "\uFE0F\u20E3";
        if (e.length === 1 && e.charCodeAt(0) >= 0xA9) return e + "\uFE0F";
        return e;
    });
}

// render.editable: your own message's content for the edit box.
function editable(raw) { return demojize(raw).replace(/\uFE0F/g, ""); }

function escapeHtml(s, quote) {
    s = s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
    if (quote) s = s.replace(/"/g, "&quot;").replace(/'/g, "&#x27;");
    return s;
}

var USER_RE = /<@!?(\d+)>/g;
var ROLE_RE = /<@&(\d+)>/g;
var CHANNEL_RE = /<#(\d+)>/g;
var CUSTOM_EMOJI_RE = /<a?:(\w+):\d+>/g;
var TIMESTAMP_RE = /<t:(-?\d+)(?::[tTdDfFR])?>/g;
var URL_RE = /https?:\/\/[^\s<]+/g;

// r: {user(id), role(id), channel(id)} -> name or null
function toText(raw, r) {
    var s = raw.replace(USER_RE, function (m, id) { return "@" + (r.user(id) || "unknown"); });
    s = s.replace(ROLE_RE, function (m, id) { return "@" + (r.role(id) || "role"); });
    s = s.replace(CHANNEL_RE, function (m, id) { return "#" + (r.channel(id) || "channel"); });
    s = s.replace(CUSTOM_EMOJI_RE, function (m, name) { return ":" + name + ":"; });
    s = s.replace(TIMESTAMP_RE, function (m, t) { return fmtTs(parseInt(t, 10)); });
    return demojize(s);
}

function font(color, inner, bold) {
    if (bold) inner = "<b>" + inner + "</b>";
    return '<font color="' + color + '">' + inner + "</font>";
}

// render.forwarded_html: a dim label line above a forward's original text.
function forwardedHtml(body) {
    var label = font(DIM_COLOR, "<i>Forwarded</i>");
    return body ? label + "<br>" + body : label;
}

// The StyledText subset (<b> <i> <u> <font color> <br>). Input is untrusted: escape
// first, then add tags. JavaScriptCore here has no lookbehind, so the italic rules
// match the character before as a group and put it back.
function toHtml(raw, r) {
    var stash = [];
    function keep(fragment) {
        stash.push(fragment);
        return "\x00" + (stash.length - 1) + "\x00";
    }
    var s = raw;
    // 1) Code first, so nothing inside it is treated as markdown or mentions.
    s = s.replace(/```(?:\w+\n)?([\s\S]*?)```/g, function (m, code) {
        code = code.replace(/^\n+/, "").replace(/\n+$/, "");
        return keep(font(CODE_COLOR, escapeHtml(code, true).replace(/\n/g, "<br>")));
    });
    s = s.replace(/`([^`\n]+)`/g, function (m, code) { return keep(font(CODE_COLOR, escapeHtml(code, true))); });
    // 2) Mentions and friends become pre-rendered spans.
    s = s.replace(USER_RE, function (m, id) {
        return keep(font(MENTION_COLOR, "@" + escapeHtml(r.user(id) || "unknown", true), true));
    });
    s = s.replace(ROLE_RE, function (m, id) {
        return keep(font(MENTION_COLOR, "@" + escapeHtml(r.role(id) || "role", true), true));
    });
    s = s.replace(CHANNEL_RE, function (m, id) {
        return keep(font(MENTION_COLOR, "#" + escapeHtml(r.channel(id) || "channel", true), true));
    });
    s = s.replace(/@(everyone|here)\b/g, function (m, w) { return keep(font(MENTION_COLOR, "@" + w, true)); });
    s = s.replace(CUSTOM_EMOJI_RE, function (m, name) { return keep(font(DIM_COLOR, ":" + escapeHtml(name, true) + ":")); });
    s = s.replace(TIMESTAMP_RE, function (m, t) { return keep(font(MENTION_COLOR, fmtTs(parseInt(t, 10)))); });
    s = s.replace(URL_RE, function (m) { return keep(font(LINK_COLOR, escapeHtml(m, true))); });
    // 3) Escape the remaining user text, then apply inline markdown.
    s = escapeHtml(demojize(s), false);
    s = s.replace(/\|\|(.+?)\|\|/g, function () { return font(DIM_COLOR, "[spoiler]"); });
    s = s.replace(/\*\*(.+?)\*\*/g, "<b>$1</b>");
    s = s.replace(/__(.+?)__/g, "<u>$1</u>");
    s = s.replace(/(^|[^\w*])\*(?!\s)(.*?\S)\*(?![\w*])/g, "$1<i>$2</i>");
    s = s.replace(/(^|[^\w_])_(?!\s)(.*?\S)_(?![\w_])/g, "$1<i>$2</i>");
    s = s.replace(/~~(.+?)~~/g, function (m, inner) { return font(DIM_COLOR, inner); });
    s = s.replace(/^&gt; ?(.*)$/gm, function (m, inner) { return font(DIM_COLOR, "| " + inner); });
    s = s.replace(/\n/g, "<br>");
    // 4) Put the stashed fragments back.
    return s.replace(/\x00(\d+)\x00/g, function (m, i) { return stash[parseInt(i, 10)]; });
}

// Counts code points like Python, so an emoji's surrogate pair is never cut in half.
function snippet(text, n) {
    if (n === undefined) n = 80;
    text = text.replace(/\s+/g, " ").replace(/^ /, "").replace(/ $/, "");
    var cps = 0, i = 0, cut = -1;
    while (i < text.length) {
        if (cps === n - 1) cut = i;
        var c = text.charCodeAt(i);
        i += c >= 0xD800 && c <= 0xDBFF && i + 1 < text.length ? 2 : 1;
        cps++;
    }
    return cps <= n ? text : text.substring(0, cut) + "\u2026";
}

function mediaPath(url, size, circle) {
    if (!url) return null;
    var p = "/media?s=" + size + "&u=" + encodeURIComponent(url);
    return circle ? p + "&shape=circle" : p;
}

function avatarPath(name, size) {
    return "/avatar?s=" + (size || 40) + "&name=" + encodeURIComponent(name);
}

// GIFs: render.py's gif_url / message_gif / gif_result, kept in step with it.
var GIF_SIZE = 200;
var GIF_MAX_BYTES = 3 * 1024 * 1024;
var TENOR_RE = /^https:\/\/(?:media\d*|c)\.tenor\.com\/([A-Za-z0-9_-]{6,})\/([A-Za-z0-9_.-]+?)\.(?:gif|mp4|webm|png|webp|jpg)$/;
var GIPHY_RE = /^https:\/\/(?:media\d*|i)\.giphy\.com\/media\/(?:v1\.[^\/]+\/)?([A-Za-z0-9]+)\//;

function gifUrl(url) {
    if (!url) return null;
    var m = TENOR_RE.exec(url);
    if (m) return "https://media.tenor.com/" + m[1].substring(0, m[1].length - 5) + "AAAAM/" + m[2] + ".gif";
    m = GIPHY_RE.exec(url);
    if (m) return "https://media.giphy.com/media/" + m[1] + "/200w.gif";
    var parts = url.split("/");
    var host = url.indexOf("https://") === 0 && parts.length > 3 ? parts[2].toLowerCase() : "";
    var hostOk = host === "cdn.discordapp.com" || /\.discordapp\.net$/.test(host);
    if (hostOk && /\.gif$/.test(url.split("?")[0].toLowerCase())) return url;
    return null;
}

function gifPath(url, size) {
    return "/gif?s=" + (size || GIF_SIZE) + "&u=" + encodeURIComponent(url);
}

function messageGif(attachments, embeds) {
    var i;
    for (i = 0; i < attachments.length; i++) {
        var a = attachments[i];
        var name = String(a.filename || "").toLowerCase();
        if ((a.content_type === "image/gif" || /\.gif$/.test(name)) && (a.size || 0) <= GIF_MAX_BYTES) {
            var u = a.proxy_url || a.url;
            if (u) return { src: gifPath(u), thumb: mediaPath(u, 240),
                            w: a.width === undefined ? null : a.width, h: a.height === undefined ? null : a.height };
        }
    }
    for (i = 0; i < embeds.length; i++) {
        var e = embeds[i];
        if (e.type !== "gifv" && e.type !== "image") continue;
        var thumb = e.thumbnail || {}, video = e.video || {};
        var src = gifUrl(video.url) || gifUrl(e.url) || gifUrl(thumb.url);
        if (!src) continue;
        var still = thumb.proxy_url || thumb.url;
        return { src: gifPath(src), thumb: still ? mediaPath(still, 240) : null,
                 w: thumb.width || video.width || null, h: thumb.height || video.height || null };
    }
    return null;
}

// Voice messages: render.py's wave_bars / voice_path / message_voice.
var WAVE_BARS = 40;
// Strict: anything but base64 (and trailing "=") is no waveform, like Python's validate=True.
function waveBytes(s) {
    var out = [], bits = 0, acc = 0;
    for (var i = 0; i < s.length; i++) {
        var v = B64.indexOf(s.charAt(i));
        if (v < 0) {
            if (s.charAt(i) === "=") break;
            return null;
        }
        acc = (acc << 6) | v;
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            out.push((acc >> bits) & 255);
            acc &= (1 << bits) - 1;
        }
    }
    return out;
}

function waveBars(waveform, bars) {
    bars = bars || WAVE_BARS;
    if (!waveform) return "";
    var amp = waveBytes(String(waveform));
    if (!amp || !amp.length) return "";
    var out = "";
    for (var i = 0; i < bars; i++) {
        var a = Math.floor(i * amp.length / bars);
        var b = Math.max(a + 1, Math.floor((i + 1) * amp.length / bars));
        var peak = 0;
        for (var j = a; j < b && j < amp.length; j++) if (amp[j] > peak) peak = amp[j];
        out += String(1 + Math.floor(peak * 8 / 255));
    }
    return out;
}

function voicePath(url) { return "/voice?u=" + encodeURIComponent(url); }

function messageVoice(attachments) {
    for (var i = 0; i < attachments.length; i++) {
        var a = attachments[i];
        var ct = String(a.content_type || "").toLowerCase();
        var name = String(a.filename || "").toLowerCase();
        var voice = a.duration_secs !== undefined && a.duration_secs !== null;
        if (!(voice || ct.indexOf("audio/") === 0)) continue;
        var u = a.url || a.proxy_url;
        if (!u) continue;
        var opus = voice || ct.indexOf("ogg") >= 0 || ct.indexOf("opus") >= 0 || /\.(ogg|opus)$/.test(name);
        return { src: voicePath(u), secs: Math.floor((a.duration_secs || 0) + 0.5),
                 wave: waveBars(a.waveform), opus: opus };
    }
    return null;
}

function gifResult(item) {
    var page = item.url || "";
    if (page.indexOf("https://") !== 0) return null;
    var anim = gifUrl(item.gif_src) || gifUrl(item.src);
    return { url: page, title: snippet(item.title || "", 60),
             preview: item.preview ? mediaPath(item.preview, 112) : null,
             src: anim ? gifPath(anim) : null,
             w: item.width === undefined ? null : item.width, h: item.height === undefined ? null : item.height };
}

// Relay-style media paths -> the image://symbiscord/ provider (native/imageprovider.h).
function imageUrl(path) {
    if (!path) return "";
    if (path.indexOf("image:") === 0 || path.indexOf("http") === 0) return path;
    var p = parseQuery(path);
    var size = parseInt(p.q.s, 10) || 40;
    if (p.path === "/media" && p.q.u)
        return "image://symbiscord/m/" + size + "/" + (p.q.shape === "circle" ? "c" : "s") + "/" +
               base64(utf8(p.q.u), true);
    if (p.path === "/avatar")
        return "image://symbiscord/l/" + size + "/" + base64(utf8(p.q.name || "?"), true);
    // Animated: AnimatedImage can't use an image provider, so it loads the (already
    // small) GIF itself; only hosts message_gif produces are let through.
    if (p.path === "/gif" && p.q.u && /^https:\/\/(cdn\.discordapp\.com|[a-z0-9.-]+\.discordapp\.net|media\.tenor\.com|media\.giphy\.com)\//.test(p.q.u))
        return p.q.u;
    return "";
}

// ==========================================================================
// Highlight (relay/symrelay/highlight.py)
// ==========================================================================

// m: {text, authorId, mentionedUserIds{}, mentionedRoleIds{}, mentionsEveryone,
//     replyToMine, isMine}
function isHighlight(m, myId) {
    if (m.isMine) return false;
    if (myId && own(m.mentionedUserIds, myId)) return true;
    // Same open policy question as highlight.py's TODO (@everyone, replies to you,
    // role pings, keywords): decide there and mirror it here.
    return false;
}

// ==========================================================================
// Message cache + read markers (relay/symrelay/store.py), in memory.
// Read markers persist (kv "rs"); messages are refetched after a restart.
// ==========================================================================

var store = {
    chans: {},        // channel id -> [rendered message, ...] oldest first
    lru: [],          // channel ids, least recently touched first
    read: {},         // channel id -> last read message id
    readDirty: false,

    list: function (cid) {
        var arr = this.chans[cid];
        var i = this.lru.indexOf(cid);
        if (i >= 0) this.lru.splice(i, 1);
        this.lru.push(cid);
        if (!arr) {
            arr = this.chans[cid] = [];
            while (this.lru.length > CACHED_CHANNELS) {
                var old = this.lru.shift();
                delete this.chans[old];
                delete synced[old];
                delete floors[old];
            }
        }
        return arr;
    },
    find: function (arr, id) {       // index of the first message with id >= `id`
        var lo = 0, hi = arr.length;
        while (lo < hi) {
            var mid = (lo + hi) >> 1;
            if (sfCmp(arr[mid].id, id) < 0) lo = mid + 1; else hi = mid;
        }
        return lo;
    },
    put: function (msg) {
        var arr = this.list(msg.channel);
        var i = this.find(arr, msg.id);
        if (i < arr.length && arr[i].id === msg.id) arr[i] = msg;
        else arr.splice(i, 0, msg);
        if (arr.length > KEEP_PER_CHANNEL + 20) arr.splice(0, arr.length - KEEP_PER_CHANNEL);
    },
    putMany: function (msgs) { for (var i = 0; i < msgs.length; i++) this.put(msgs[i]); },
    get: function (cid, id) {
        var arr = this.chans[cid];
        if (!arr) return null;
        var i = this.find(arr, id);
        return i < arr.length && arr[i].id === id ? arr[i] : null;
    },
    remove: function (cid, id) {
        var arr = this.chans[cid];
        if (!arr) return;
        var i = this.find(arr, id);
        if (i < arr.length && arr[i].id === id) arr.splice(i, 1);
    },
    latest: function (cid, limit) {
        var arr = this.chans[cid] || [];
        return arr.slice(Math.max(0, arr.length - limit));
    },
    after: function (cid, id, limit) {
        var arr = this.chans[cid] || [];
        var i = this.find(arr, id);
        if (i < arr.length && arr[i].id === id) i++;
        return arr.slice(i, i + limit);
    },
    before: function (cid, id, limit) {
        var arr = this.chans[cid] || [];
        var i = this.find(arr, id);
        return arr.slice(Math.max(0, i - limit), i);
    },
    newestId: function (cid) {
        var arr = this.chans[cid];
        return arr && arr.length ? arr[arr.length - 1].id : null;
    },
    recentAuthors: function (cid) {   // lowercased display name -> author id
        var arr = this.chans[cid] || [];
        var out = {}, n = 0;
        for (var i = arr.length - 1; i >= 0 && n < 200; i--, n++) {
            var name = arr[i].author.name.toLowerCase();
            if (!own(out, name)) out[name] = arr[i].author.id;
        }
        return out;
    },
    countsSince: function (cid, since) {
        var arr = this.chans[cid] || [];
        var unread = 0, mentions = 0;
        for (var i = arr.length - 1; i >= 0; i--) {
            if (sfCmp(arr[i].id, since) <= 0) break;
            if (arr[i].mine) continue;
            unread++;
            if (arr[i].highlight) mentions++;
        }
        return [unread, mentions];
    },
    lastRead: function (cid) { return own(this.read, cid) ? this.read[cid] : null; },
    setLastRead: function (cid, id) {
        if (!id) return;
        var cur = this.lastRead(cid);
        if (cur !== null && sfCmp(id, cur) <= 0) return;
        this.read[cid] = String(id);
        this.saveRead();
    },
    saveRead: function () {
        if (this.readDirty) return;
        this.readDirty = true;
        var self = this;
        E.setTimeout(function () {
            self.readDirty = false;
            E.kvSet("rs", JSON.stringify(self.read));
        }, 3000);
    },
    loadRead: function () {
        this.read = {};
        try { this.read = JSON.parse(E.kvGet("rs") || "{}") || {}; } catch (e) {}
    },
    reset: function () {
        this.chans = {};
        this.lru = [];
        this.read = {};
        E.kvSet("rs", null);
    }
};

// ==========================================================================
// Event hub (relay/symrelay/hub.py): numbered log, long-poll waiters
// ==========================================================================

var CHANNEL_SCOPED = { msg: 1, edit: 1, del: 1, typing: 1 };

var epochGeneration = 0;
function nextEpoch() {
    // A cursor generation, not a secret. Distinct even across resets in the same tick.
    return now().toString(36) + "-" + (++epochGeneration).toString(36);
}

var hub = {
    epoch: "",
    seq: 0,
    log: [],
    waiters: [],

    reset: function () {          // waiters get {reset:true}: they re-bootstrap
        this.epoch = nextEpoch();
        this.log = [];
        var w = this.waiters;
        this.waiters = [];
        for (var i = 0; i < w.length; i++) {
            E.clearTimeout(w[i].timer);
            w[i].cb({ epoch: this.epoch, seq: this.seq, reset: true, events: [] });
        }
    },
    publish: function (type, fields) {
        this.seq++;
        var ev = { seq: this.seq, type: type };
        for (var k in fields) if (own(fields, k)) ev[k] = fields[k];
        this.log.push(ev);
        if (this.log.length > HUB_MAX) this.log.splice(0, this.log.length - HUB_MAX);
        if (this.waiters.length) {
            var self = this;
            later(function () { self.wake(); });
        }
        return ev;
    },
    collect: function (since, channel) {
        var out = [];
        for (var i = 0; i < this.log.length; i++) {
            var ev = this.log[i];
            if (ev.seq <= since) continue;
            if (CHANNEL_SCOPED[ev.type] && ev.channel !== channel) continue;
            out.push(ev);
        }
        return out;
    },
    wake: function () {
        var keep = [];
        var w = this.waiters;
        this.waiters = [];
        for (var i = 0; i < w.length; i++) {
            var evs = this.collect(w[i].since, w[i].channel);
            if (evs.length) {
                E.clearTimeout(w[i].timer);
                w[i].cb({ epoch: this.epoch, seq: evs[evs.length - 1].seq, events: evs });
            } else {
                keep.push(w[i]);
            }
        }
        for (var j = 0; j < this.waiters.length; j++) keep.push(this.waiters[j]);
        this.waiters = keep;
    },
    // cb({epoch, seq, events}) or {reset:true}; returns {abort()}
    wait: function (since, epoch, channel, timeoutMs, cb) {
        var oldest = this.log.length ? this.log[0].seq : this.seq + 1;
        if (epoch !== this.epoch || since > this.seq || (this.log.length && since < oldest - 1)) {
            cb({ epoch: this.epoch, seq: this.seq, reset: true, events: [] });
            return { abort: function () {} };
        }
        var evs = this.collect(since, channel);
        if (evs.length || timeoutMs <= 0) {
            cb({ epoch: this.epoch, seq: evs.length ? evs[evs.length - 1].seq : this.seq, events: evs });
            return { abort: function () {} };
        }
        var self = this;
        var w = { since: since, channel: channel, cb: cb, timer: null };
        w.timer = E.setTimeout(function () {
            var i = self.waiters.indexOf(w);
            if (i < 0) return;
            self.waiters.splice(i, 1);
            // A publish may have queued a wake just before the deadline: deliver those
            // events rather than advancing the cursor past them.
            var evs = self.collect(w.since, w.channel);
            cb({ epoch: self.epoch, seq: evs.length ? evs[evs.length - 1].seq : self.seq, events: evs });
        }, timeoutMs);
        this.waiters.push(w);
        return {
            abort: function () {
                var i = self.waiters.indexOf(w);
                if (i >= 0) self.waiters.splice(i, 1);
                E.clearTimeout(w.timer);
            }
        };
    }
};

// ==========================================================================
// Send limiter (relay/symrelay/ratelimit.py)
// ==========================================================================

var bucket = {
    tokens: SEND_BURST,
    updated: 0,
    take: function () {           // 0 = go, else seconds to wait
        var t = now();
        this.tokens = Math.min(SEND_BURST, this.tokens + (t - this.updated) / SEND_INTERVAL);
        this.updated = t;
        if (this.tokens >= 1) {
            this.tokens -= 1;
            return 0;
        }
        return Math.round((1 - this.tokens) * SEND_INTERVAL / 10) / 100;
    }
};

// ==========================================================================
// Discord state (what discord.py-self keeps for the relay)
// ==========================================================================

var token = "";
var sessionGen = 0;             // init/shutdown/account change: stale callbacks are dropped
var me = null;                 // {id, username, global_name, avatar, discriminator}
var users = {};                // id -> user
var guilds = {};               // id -> guild (see addGuild)
var channels = {};             // id -> channel (see addChannel)
var acked = {};                // channel id -> last acked message id (Discord read state)
var members = {};              // gid + ":" + uid -> {nick, roles, avatar}, from messages
var membersCount = 0;
var deletedMsgs = {};          // cid + ":" + id -> when removed (history fetch races)
var deletedMsgsCount = 0;
var pendingGuilds = {};        // current role fetch snapshot by guild
var ready = false;             // gateway session up
var everReady = false;         // a READY arrived since sign-in
var synced = {};               // channels whose latest page was fetched this session
var floors = {};               // channel -> oldest id from which the cache is gap-free
var historyGen = 0;            // fresh READY invalidates snapshots; RESUMED preserves them
var historyFetches = [];       // in-flight pages whose reaction snapshots may race the gateway
var sends = {};                // nonce -> {t, done, msg, err, waiters[]}
var ackToken = null;
var subscribed = {};           // guild id -> channel id subscribed to (op 37)
var statusRevision = 0;
var myStatus = "online";       // online | idle | dnd | invisible, from the account's settings

function displayName(u) {
    if (!u) return null;
    return u.global_name || u.username || null;
}

function rememberUser(u) {
    if (!u || !u.id) return;
    var old = users[u.id];
    if (!old || u.username) users[u.id] = u;
}

function rememberMember(gid, uid, m) {
    if (!gid || !uid || !m) return;
    if (membersCount > 3000) { members = {}; membersCount = 0; }
    var k = gid + ":" + uid;
    if (!own(members, k)) membersCount++;
    members[k] = { nick: m.nick || null, roles: m.roles || [], avatar: m.avatar || null };
    if (me && uid === me.id && guilds[gid]) guilds[gid].member = members[k];
}

function memberOf(gid, uid) {
    if (!gid || gid === DM_GUILD) return null;
    var k = gid + ":" + uid;
    return own(members, k) ? members[k] : null;
}

function nameIn(gid, user) {
    if (!user) return null;
    var m = memberOf(gid, user.id);
    return (m && m.nick) || displayName(user);
}

function roleColor(gid, roleIds) {
    var g = guilds[gid];
    if (!g || !roleIds) return null;
    var best = null;
    for (var i = 0; i < roleIds.length; i++) {
        var r = g.roles[roleIds[i]];
        if (r && r.color && (!best || r.position > best.position)) best = r;
    }
    if (!best) return null;
    var hex = best.color.toString(16);
    while (hex.length < 6) hex = "0" + hex;
    return "#" + hex;
}

function cdnAvatar(user, gid, member) {
    if (member && member.avatar && gid && gid !== DM_GUILD)
        return "https://cdn.discordapp.com/guilds/" + gid + "/users/" + user.id + "/avatars/" +
               member.avatar + ".png?size=64";
    if (user.avatar)
        return "https://cdn.discordapp.com/avatars/" + user.id + "/" + user.avatar + ".png?size=64";
    var idx = (!user.discriminator || user.discriminator === "0")
        ? sfDiv(user.id, 4194304).q % 6
        : parseInt(user.discriminator, 10) % 5;
    return "https://cdn.discordapp.com/embed/avatars/" + idx + ".png";
}

function addGuild(g) {
    if (g.properties) {
        for (var k in g.properties) if (own(g.properties, k) && !own(g, k)) g[k] = g.properties[k];
    }
    var old = guilds[g.id];
    var roles = {};
    var everyone = 0;
    var rl = g.roles || [];
    for (var i = 0; i < rl.length; i++) {
        var r = rl[i];
        roles[r.id] = { name: r.name, color: r.color || 0, position: r.position || 0,
                        perms: low32(r.permissions) };
        if (r.id === g.id) everyone = roles[r.id].perms;
    }
    var guild = {
        id: g.id,
        name: g.name || (old ? old.name : "?"),
        icon: g.icon !== undefined ? g.icon : (old ? old.icon : null),
        owner: g.owner_id || (old ? old.owner : null),
        roles: rl.length ? roles : (old ? old.roles : {}),
        everyone: rl.length ? everyone : (old ? old.everyone : 0),
        member: old ? old.member : null,
        unavailable: !!g.unavailable
    };
    guilds[g.id] = guild;
    if (me) {
        var mine = memberOf(g.id, me.id);
        if (mine) guild.member = mine;
    }
    addGuildChannels(g);
    var ms = g.members || [];
    for (var n = 0; n < ms.length; n++)
        if (ms[n].user) rememberMember(g.id, ms[n].user.id, ms[n]);
}

function addGuildChannels(g) {
    var chs = g.channels || [];
    for (var j = 0; j < chs.length; j++) {
        chs[j].guild_id = g.id;
        addChannel(chs[j]);
    }
}

// The native socket drops `members` from frames over 64 KiB, so a GUILD_CREATE for a
// big or newly joined guild can arrive without our own member. Fetch it before the
// channel tree is built: role-gated channels depend on those roles.
function fetchSelfMember(g) {
    pendingGuilds[g.id] = g;
    // Apply channels now so later gateway updates and deletes win while we fetch
    // the member. Refresh known guild metadata before checking channel permissions.
    if (own(guilds, g.id)) addGuild(g);
    else addGuildChannels(g);
    g.channels = [];
    api("GET", "/users/@me/guilds/" + g.id + "/member", null, function (err, m) {
        if (!token || pendingGuilds[g.id] !== g) return;
        delete pendingGuilds[g.id];
        if (!err && m && m.user && me && m.user.id === me.id)
            rememberMember(g.id, me.id, m);
        if (!own(guilds, g.id)) {
            addGuild(g);
        } else if (me) {
            var mine = memberOf(g.id, me.id);
            if (mine) guilds[g.id].member = mine;
        }
        hub.publish("tree", {});
        subscribeAll();
    });
}

function addChannel(c) {
    var old = channels[c.id];
    var ch = {
        id: c.id,
        type: c.type,
        guild: c.guild_id || (c.type === 1 || c.type === 3 ? DM_GUILD : (old ? old.guild : null)),
        name: c.name || "",
        position: c.position || 0,
        parent: c.parent_id || null,
        overwrites: c.permission_overwrites || (old ? old.overwrites : []),
        topic: c.topic || "",
        last: c.last_message_id || (old ? old.last : null),
        recipients: []
    };
    if (c.recipient_ids) ch.recipients = c.recipient_ids;
    else if (c.recipients) {
        for (var i = 0; i < c.recipients.length; i++) {
            rememberUser(c.recipients[i]);
            ch.recipients.push(c.recipients[i].id);
        }
    }
    channels[c.id] = ch;
}

function removeGuild(gid) {
    for (var cid in channels) if (own(channels, cid) && channels[cid].guild === gid) delete channels[cid];
    delete guilds[gid];
    delete subscribed[gid];
}

// Discord's permission algorithm, low 32 bits (everything Symbiscord checks is there).
function permsFor(ch) {
    var g = guilds[ch.guild];
    if (!g || !me) return 0;
    if (g.owner === me.id) return P_ALL;
    var myRoles = g.member ? g.member.roles : [];
    var p = g.everyone;
    var i, r;
    for (i = 0; i < myRoles.length; i++) {
        r = g.roles[myRoles[i]];
        if (r) p = (p | r.perms) >>> 0;
    }
    if (p & P_ADMIN) return P_ALL;
    var ow = ch.overwrites || [];
    var roleAllow = 0, roleDeny = 0, memberOw = null;
    for (i = 0; i < ow.length; i++) {
        var o = ow[i];
        if (o.id === g.id) {
            p = ((p & ~low32(o.deny)) | low32(o.allow)) >>> 0;
        } else if (o.type === 1 || o.type === "member") {
            if (o.id === me.id) memberOw = o;
        } else if (myRoles.indexOf(o.id) >= 0) {
            roleAllow = (roleAllow | low32(o.allow)) >>> 0;
            roleDeny = (roleDeny | low32(o.deny)) >>> 0;
        }
    }
    p = ((p & ~roleDeny) | roleAllow) >>> 0;
    if (memberOw) p = ((p & ~low32(memberOw.deny)) | low32(memberOw.allow)) >>> 0;
    return p;
}

function readable(ch) {
    if (!ch) return false;
    if (ch.type === 1 || ch.type === 3) return true;
    if (ch.type !== 0 && ch.type !== 5) return false;
    var g = guilds[ch.guild];
    if (!g || g.unavailable) return false;
    var p = permsFor(ch);
    return (p & P_VIEW) !== 0 && (p & P_HISTORY) !== 0;
}

function dmName(ch) {
    if (ch.type === 1) {
        var u = users[ch.recipients[0]];
        return displayName(u) || "Unknown user";
    }
    if (ch.name) return ch.name;
    var names = [];
    for (var i = 0; i < ch.recipients.length; i++) {
        var n = displayName(users[ch.recipients[i]]);
        if (n) names.push(n);
    }
    return names.length ? names.join(", ") : "Group";
}

// The relay's Bridge._chan(): what /bootstrap and /channels list
function chanInfo(ch) {
    if (ch.type === 1 || ch.type === 3) {
        var name = dmName(ch), peer = ch.type === 1 ? users[ch.recipients[0]] : null;
        return { id: ch.id, name: name, kind: ch.type === 1 ? "dm" : "group", category: null,
                 icon: peer ? mediaPath(cdnAvatar(peer, null, null), 40, true) : avatarPath(name, 40),
                 position: 0, topic: "", guild: DM_GUILD, last_message_id: ch.last,
                 acked_id: acked[ch.id] || null };
    }
    var cat = ch.parent ? channels[ch.parent] : null;
    return { id: ch.id, name: ch.name, kind: "text", category: cat ? cat.name : null,
             position: (cat ? cat.position : -1) * 10000 + ch.position, topic: snippet(ch.topic || "", 120),
             guild: ch.guild, last_message_id: ch.last, acked_id: acked[ch.id] || null };
}

function channelInfo(cid) {
    var ch = channels[cid];
    return ch && readable(ch) ? chanInfo(ch) : null;
}

function guildChannels(gid) {
    var out = [], cid, ch;
    if (gid === DM_GUILD) {
        for (cid in channels) {
            ch = channels[cid];
            if (own(channels, cid) && (ch.type === 1 || ch.type === 3)) out.push(chanInfo(ch));
        }
        out.sort(function (a, b) { return sfCmp(b.last_message_id || "0", a.last_message_id || "0"); });
        out = out.slice(0, DM_LIMIT);
        for (var i = 0; i < out.length; i++) out[i].position = i;
        return out;
    }
    for (cid in channels) {
        ch = channels[cid];
        if (own(channels, cid) && ch.guild === gid && readable(ch)) out.push(chanInfo(ch));
    }
    out.sort(function (a, b) { return a.position - b.position || sfCmp(a.id, b.id); });
    return out;
}

function guildEntries() {
    var out = [], list = [];
    for (var cid in channels) {
        if (own(channels, cid) && channels[cid].guild === DM_GUILD) {
            out.push({ id: DM_GUILD, name: "Direct Messages", icon: avatarPath("@", 48) });
            break;
        }
    }
    for (var gid in guilds) if (own(guilds, gid) && !guilds[gid].unavailable) list.push(guilds[gid]);
    list.sort(function (a, b) {
        var x = a.name.toLowerCase(), y = b.name.toLowerCase();
        return x < y ? -1 : x > y ? 1 : 0;
    });
    for (var i = 0; i < list.length; i++) {
        var g = list[i];
        out.push({ id: g.id, name: g.name,
                   icon: g.icon ? mediaPath("https://cdn.discordapp.com/icons/" + g.id + "/" + g.icon + ".png?size=64", 48, true)
                                : avatarPath(g.name, 48) });
    }
    return out;
}

function meInfo() {
    if (!token) return { id: null, name: "(signed out)", avatar: null };
    if (!me) return { id: null, name: "(connecting)", avatar: null };
    return { id: me.id, name: displayName(me), avatar: mediaPath(cdnAvatar(me, null, null), 40, true),
             status: myStatus };
}

// ==========================================================================
// Discord message -> phone JSON (discord_bridge.Bridge.render)
// ==========================================================================

var SYSTEM_TEXT = {
    1: "{a} added someone to the group.",
    2: "{a} removed someone from the group.",
    3: "{a} started a call.",
    4: "{a} changed the channel name: {c}",
    5: "{a} changed the channel icon.",
    6: "{a} pinned a message to this channel.",
    7: "{a} joined the server.",
    8: "{a} just boosted the server!",
    9: "{a} just boosted the server! It reached Level 1!",
    10: "{a} just boosted the server! It reached Level 2!",
    11: "{a} just boosted the server! It reached Level 3!",
    12: "{a} added a channel to follow.",
    18: "{a} started a thread: {c}",
    21: "Thread starter message",
    24: "AutoMod flagged a message.",
    46: "A poll has closed."
};

function resolvers(gid, msg, snapshot) {
    var names = {};
    var ms = (msg && msg.mentions) || [];
    for (var i = 0; i < ms.length; i++) {
        var u = ms[i];
        if (!snapshot) {
            rememberUser(u);
            if (u.member) rememberMember(gid, u.id, u.member);
        }
        names[u.id] = (u.member && u.member.nick) || nameIn(gid, u) || displayName(u);
    }
    return {
        user: function (id) { return names[id] || nameIn(gid, users[id]) || null; },
        role: function (id) {
            var g = guilds[gid];
            return g && g.roles[id] ? g.roles[id].name : null;
        },
        channel: function (id) { return channels[id] ? (channels[id].name || dmName(channels[id])) : null; }
    };
}

// render.reaction / render.apply_reaction
function reactionEntry(name, emojiId, count, me) {
    var key, label;
    if (emojiId) {
        key = (name || "_") + ":" + emojiId;
        label = ":" + (name || "emoji") + ":";
    } else if (name) {
        key = name;
        label = demojize(name).replace(/\uFE0F/g, "");
    } else return null;
    return { key: key, label: label, n: Math.max(0, count | 0), me: !!me };
}

function reactionIdentity(key) {
    var custom = /^[\w~]+:(\d+)$/.exec(key);
    return custom ? ":" + custom[1] : key;
}

function applyReaction(reactions, entry, delta, mine) {
    var out = [], hit = null, i;
    var identity = reactionIdentity(entry.key);
    reactions = reactions || [];
    for (i = 0; i < reactions.length; i++) {
        var r = reactions[i];
        var c = { key: r.key, label: r.label, n: r.n, me: r.me };
        if (reactionIdentity(c.key) === identity) {
            hit = c;
            // Nameless events can identify a custom emoji but cannot rename it.
            if (entry.key !== "_" + identity || entry.label !== ":emoji:") {
                hit.key = entry.key;
                hit.label = entry.label;
            }
        }
        out.push(c);
    }
    if (!hit) {
        if (delta <= 0 || out.length >= MAX_REACTIONS) return out;
        hit = { key: entry.key, label: entry.label, n: 0, me: false };
        out.push(hit);
    }
    if (mine) {
        if (hit.me === (delta > 0)) return out;   // already so: our own echo
        hit.me = delta > 0;
    }
    hit.n = Math.max(0, hit.n + (delta > 0 ? 1 : -1));
    var kept = [];
    for (i = 0; i < out.length; i++) if (out[i].n > 0) kept.push(out[i]);
    return kept;
}

function renderReactions(rx) {
    var reactions = [];
    rx = rx || [];
    for (var i = 0; i < rx.length && reactions.length < MAX_REACTIONS; i++) {
        var emoji = rx[i].emoji || {};
        var item = reactionEntry(emoji.name, emoji.id, rx[i].count || 0, rx[i].me);
        if (item) reactions.push(item);
    }
    return reactions;
}

function renderMsg(m) {
    var ch = channels[m.channel_id];
    var gid = m.guild_id || (ch ? ch.guild : null) || DM_GUILD;
    var author = m.author || { id: "0", username: "unknown" };
    rememberUser(author);
    if (m.member) rememberMember(gid, author.id, m.member);
    var type = m.type || 0;
    // A forward carries the original in a snapshot; show that, under a "Forwarded" label.
    var snaps = m.message_snapshots;
    var fwd = m.message_reference && m.message_reference.type === 1 && snaps instanceof Array &&
              snaps.length && snaps[0] && snaps[0].message ? snaps[0].message : null;
    var src = fwd || m;
    var raw = src.content || "";
    var r = resolvers(gid, src, !!fwd);
    var name = (m.member && m.member.nick) || nameIn(gid, author) || "unknown";

    var sysText = null;
    if (type !== 0 && type !== 19 && type !== 20 && type !== 23) {
        var tpl = SYSTEM_TEXT[type];
        sysText = tpl ? tpl.replace("{a}", name).replace("{c}", toText(raw, r)) : (raw ? toText(raw, r) : "System message");
    }

    var text = raw ? toText(raw, r) : "";
    var attachments = [];
    var at = src.attachments || [];
    for (var i = 0; i < at.length; i++) {
        var a = at[i];
        var isImg = String(a.content_type || "").indexOf("image/") === 0;
        attachments.push({ name: a.filename, size: a.size, image: isImg,
                           w: a.width === undefined ? null : a.width, h: a.height === undefined ? null : a.height,
                           thumb: isImg ? mediaPath(a.proxy_url || a.url, 240) : null });
    }
    var embeds = [];
    var em = src.embeds || [];
    for (var j = 0; j < em.length && j < 2; j++) {
        var e = em[j];
        var title = e.title || (e.author ? e.author.name : null);
        var desc = e.description || "";
        if (title || desc) {
            var col = null;
            if (e.color) {
                col = e.color.toString(16);
                while (col.length < 6) col = "0" + col;
                col = "#" + col;
            }
            embeds.push({ title: toText(title || "", r), text: snippet(toText(desc, r), 280), color: col });
        }
    }
    var gif = messageGif(at, em);
    var voice = messageVoice(at);
    // A message that is only a GIF link shows just the GIF, like Discord does.
    var bare = String(raw || "").replace(/^\s+|\s+$/g, "");
    var onlyLink = false;
    if (gif && !sysText && bare !== "" && bare.indexOf(" ") < 0)
        for (var g = 0; g < em.length; g++) if (em[g].url === bare) onlyLink = true;
    var reply = null;
    var refId = m.message_reference ? m.message_reference.message_id : null;
    var ref = fwd ? null : m.referenced_message;
    if (ref && ref.id) {
        rememberUser(ref.author);
        reply = { id: ref.id, author: nameIn(gid, ref.author) || "unknown",
                  text: snippet(toText(ref.content || "", resolvers(gid, ref)) || "[attachment]", 80) };
    }

    var mine = !!(me && author.id === me.id);
    var dm = gid === DM_GUILD;
    var mentioned = {}, roles = {};
    var ms = m.mentions || [];
    for (var k = 0; k < ms.length; k++) mentioned[ms[k].id] = true;
    var mr = m.mention_roles || [];
    for (var n = 0; n < mr.length; n++) roles[mr[n]] = true;
    var parent = refId && ch ? store.get(ch.id, refId) : null;
    var highlight = isHighlight({
        text: text, authorId: author.id, mentionedUserIds: mentioned, mentionedRoleIds: roles,
        mentionsEveryone: !!m.mention_everyone, replyToMine: !!(parent && parent.mine), isMine: mine
    }, me ? me.id : null) || (dm && !mine);   // a DM to you always counts

    var member = m.member || memberOf(gid, author.id);
    var out = {
        id: m.id,
        channel: m.channel_id,
        guild: gid,
        author: {
            id: author.id,
            name: name,
            avatar: mediaPath(cdnAvatar(author, gid, member), 40, true),
            color: member ? roleColor(gid, member.roles) : null,
            bot: !!author.bot
        },
        text: sysText || (onlyLink ? "" : text),
        html: sysText ? "<i>" + escapeHtml(sysText, true) + "</i>"
            : fwd ? forwardedHtml(onlyLink ? "" : toHtml(raw, r)) : (onlyLink ? "" : toHtml(raw, r)),
        system: !!sysText,
        ts: sfTime(m.id),
        edited: !!m.edited_timestamp,
        mine: mine,
        highlight: highlight,
        nonce: m.nonce === undefined || m.nonce === null ? null : String(m.nonce),
        reply: reply,
        attachments: attachments,
        embeds: embeds,
        gif: gif,
        voice: voice,
        reactions: renderReactions(m.reactions)
    };
    if (mine && !sysText && !fwd) out.raw = editable(raw);   // Discord can't edit a forward
    return out;
}

// ==========================================================================
// The relay core (relay/symrelay/core.py)
// ==========================================================================

function unreadState(cid, lastMessageId, ackedId) {
    var lastRead = store.lastRead(cid);
    if (ackedId && (lastRead === null || sfCmp(ackedId, lastRead) > 0)) {
        store.setLastRead(cid, ackedId);       // read on another device: follow it
        lastRead = ackedId;
    }
    if (lastRead === null) {                    // first sight: everything so far is read
        var start = sfMax(lastMessageId, store.newestId(cid)) || "0";
        store.setLastRead(cid, start);
        lastRead = start;
    }
    var c = store.countsSince(cid, lastRead);
    var has = c[0] > 0 || (!!lastMessageId && sfCmp(lastMessageId, lastRead) > 0);
    return { unread: c[0], mentions: c[1], has_unread: has };
}

function publishUnread(cid, ping, activity) {
    var info = channelInfo(cid);
    if (!info) return;
    var st = unreadState(cid, info.last_message_id, info.acked_id);
    var f = { channel: cid, guild: info.guild, unread: st.unread, mentions: st.mentions,
              has_unread: st.has_unread };
    if (activity && info.guild === DM_GUILD) f.activity = true;
    if (ping) f.ping = { author: ping.author.name, text: snippet(ping.text, 80), channel_name: info.name, id: ping.id };
    hub.publish("unread", f);
}

function ingest(msg) {
    var cid = msg.channel;
    if (store.lastRead(cid) === null) store.setLastRead(cid, sfDec(msg.id));
    store.put(msg);
    hub.publish("msg", { channel: cid, message: msg });
    if (msg.mine) store.setLastRead(cid, msg.id);
    publishUnread(cid, msg.highlight ? msg : null, true);
}

function ingestEdit(msg) {
    if (store.get(msg.channel, msg.id)) store.put(msg);   // never adds a stray old message
    hub.publish("edit", { channel: msg.channel, message: msg });
}

// Apply deltas to held messages and mark any overlapping history snapshots.
function copyMsg(m) {
    var c = {}, k;
    for (k in m) if (own(m, k)) c[k] = m[k];
    return c;
}

function ingestReaction(cid, mid, entry, delta, mine) {
    if (!entry) return;
    noteHistoryReaction(cid, mid);
    var msg = store.get(cid, mid);
    if (!msg) return;
    var c = copyMsg(msg);          // published events keep the copy they were sent with
    c.reactions = applyReaction(msg.reactions, entry, delta, mine);
    ingestEdit(c);
}

function ingestReactionClear(cid, mid, key) {
    noteHistoryReaction(cid, mid);
    var msg = store.get(cid, mid);
    if (!msg) return;
    var c = copyMsg(msg), keep = [], rs = msg.reactions || [];
    var identity = key === null ? null : reactionIdentity(key);
    for (var i = 0; i < rs.length; i++)
        if (identity !== null && reactionIdentity(rs[i].key) !== identity) keep.push(rs[i]);
    c.reactions = keep;
    ingestEdit(c);
}

function ingestDelete(cid, id) {
    // Remember the tombstone: a history page fetched just before this delete can
    // still arrive afterwards and must not put the message back.
    var k = cid + ":" + id;
    if (!own(deletedMsgs, k)) deletedMsgsCount++;
    deletedMsgs[k] = now();
    if (deletedMsgsCount > 2000) pruneDeletedMsgs();
    store.remove(cid, id);
    hub.publish("del", { channel: cid, id: id });
    publishUnread(cid);
}

function pruneDeletedMsgs() {
    var cutoff = now() - 600000, keep = {}, n = 0, k;
    for (k in deletedMsgs)
        if (own(deletedMsgs, k) && deletedMsgs[k] >= cutoff) { keep[k] = deletedMsgs[k]; n++; }
    deletedMsgs = keep;
    deletedMsgsCount = n;
}

function wasDeleted(cid, id) {
    return own(deletedMsgs, cid + ":" + id);
}

function readElsewhere(cid, id) {
    var last = store.lastRead(cid);
    if (last === null || sfCmp(id, last) > 0) {
        store.setLastRead(cid, id);
        publishUnread(cid);
    }
}

function guildList() {
    var out = [];
    var gs = guildEntries();
    for (var i = 0; i < gs.length; i++) {
        var g = gs[i];
        var chs = guildChannels(g.id);
        var unread = 0, mentions = 0, has = false;
        for (var j = 0; j < chs.length; j++) {
            var st = unreadState(chs[j].id, chs[j].last_message_id, chs[j].acked_id);
            unread += st.unread;
            mentions += st.mentions;
            has = has || st.has_unread;
        }
        out.push({ id: g.id, name: g.name, icon: g.icon, unread: unread, mentions: mentions, has_unread: has });
    }
    return out;
}

function channelList(gid) {
    var out = [];
    var chs = guildChannels(gid);
    for (var i = 0; i < chs.length; i++) {
        var c = chs[i];
        var st = unreadState(c.id, c.last_message_id, c.acked_id);
        out.push({ id: c.id, name: c.name, kind: c.kind, icon: c.icon || null, category: c.category, position: c.position,
                   topic: c.topic, guild: c.guild, unread: st.unread, mentions: st.mentions,
                   has_unread: st.has_unread });
    }
    return out;
}

function bootstrapData() {
    var gs = guildList();
    for (var i = 0; i < gs.length; i++) gs[i].channels = channelList(gs[i].id);
    return { epoch: hub.epoch, seq: hub.seq, ready: ready, stopped: gw.halted, signed_in: !!token,
             me: meInfo(), guilds: gs };
}

// /messages: the relay's synced / floor / gap logic. cb(err, result)
function messages(cid, after, before, limit, cb) {
    if (!channelInfo(cid)) return cb(new BackendError(404, "unknown_channel"));
    limit = Math.max(1, Math.min(100, limit || 50));
    if (!synced[cid]) {
        history(cid, 50, null, function (err, page, rawCount, oldest) {
            if (err) return cb(err);
            store.putMany(page);
            synced[cid] = true;
            floors[cid] = rawCount < 50 ? "0" : oldest;
            messagesSynced(cid, after, before, limit, cb);
        });
        return;
    }
    messagesSynced(cid, after, before, limit, cb);
}

function messagesSynced(cid, after, before, limit, cb) {
    var floor = floors[cid] || "0";
    if (before) {
        var local = store.before(cid, before, limit);
        if (local.length === limit && sfCmp(local[0].id, floor) >= 0)
            return cb(null, { messages: local, more_before: true });
        history(cid, limit, before, function (err, page, rawCount, oldest) {
            if (err) return cb(err);
            store.putMany(page);
            if (sfCmp(before, floor) >= 0) {
                // min(floor, oldest) like the relay; a floor of 0 (no gap) stays 0
                floors[cid] = rawCount < limit ? "0"
                    : (floor !== "0" && sfCmp(oldest, floor) < 0 ? oldest : floor);
            }
            cb(null, { messages: page, more_before: rawCount === limit });
        });
        return;
    }
    if (after) {
        if (sfCmp(after, floor) < 0) return cb(null, { messages: store.latest(cid, limit), gap: true });
        var newer = store.after(cid, after, limit + 1);
        if (newer.length > limit) return cb(null, { messages: store.latest(cid, limit), gap: true });
        return cb(null, { messages: newer });
    }
    var latest = store.latest(cid, limit);
    // A floor of "0" means Discord had nothing older. A nonzero floor still marks a
    // full REST page when deletes shrink the cache.
    var more = latest.length === limit ||
        (floor !== "0" && (!latest.length || sfCmp(latest[0].id, floor) >= 0));
    cb(null, { messages: latest, more_before: more });
}

function markRead(cid, messageId) {
    var info = channelInfo(cid);
    if (!info) throw new BackendError(404, "unknown_channel");
    if (!messageId) messageId = sfMax(info.last_message_id, store.newestId(cid));
    if (messageId) {
        store.setLastRead(cid, messageId);
        ack(cid, messageId);                 // your other devices stop showing it as unread
    }
    publishUnread(cid);
    info = channelInfo(cid);
    return unreadState(cid, info.last_message_id, info.acked_id);
}

// '@Alice' typed on the phone becomes a real <@id> ping for authors seen recently.
function expandMentions(cid, content) {
    var authors = store.recentAuthors(cid);
    return content.replace(/(^|[^\w<])@([^\s@<>]+)/g, function (m, pre, name) {
        var uid = own(authors, name.toLowerCase()) ? authors[name.toLowerCase()] : null;
        return uid ? pre + "<@" + uid + ">" : m;
    });
}

function send(cid, content, nonce, replyTo, cb) {
    content = emojize(String(content || "").replace(/^\s+/, "").replace(/\s+$/, ""));
    if (!content) return cb(new BackendError(400, "empty_message"));
    if (content.length > MAX_CONTENT) return cb(new BackendError(400, "too_long", "max " + MAX_CONTENT + " characters"));
    if (!channelInfo(cid)) return cb(new BackendError(404, "unknown_channel"));

    var t = now(), k;
    for (k in sends) if (own(sends, k) && t - sends[k].t > NONCE_TTL) delete sends[k];
    if (nonce && own(sends, nonce)) {
        // A retry of a send we already performed (or are performing): same answer, no repost.
        var s = sends[nonce];
        if (s.done) return cb(null, s.msg);
        s.waiters.push(cb);
        return;
    }
    var wait = bucket.take();
    if (wait) {
        var e = new BackendError(429, "rate_limited");
        e.retryAfter = wait;
        return cb(e);
    }
    var entry = { t: t, done: false, msg: null, waiters: [cb] };
    if (nonce) sends[nonce] = entry;
    var body = { content: expandMentions(cid, content), tts: false, flags: 0,
                 allowed_mentions: { parse: ["users"], replied_user: false } };
    if (nonce) {
        body.nonce = nonce;
        body.enforce_nonce = true;   // a retry returns the message Discord already made
    }
    if (replyTo) body.message_reference = { message_id: String(replyTo), channel_id: cid, fail_if_not_exists: false };
    api("POST", "/channels/" + cid + "/messages", body, function (err, m) {
        var w = entry.waiters;
        entry.waiters = [];
        if (err) {
            if (nonce && sends[nonce] === entry) delete sends[nonce];   // allow a genuine retry
            if (err.status === 403) err = new BackendError(403, "forbidden", "you can't send messages here");
            for (var i = 0; i < w.length; i++) w[i](err);
            return;
        }
        var msg = renderMsg(m);
        entry.done = true;
        entry.msg = msg;
        for (var j = 0; j < w.length; j++) w[j](null, msg);
    });
}

// A photo (a picture file on the phone), with optional text: Discord's multipart create
// message. The native side shrinks and re-encodes it (no EXIF leaves the phone).
// Nonces de-duplicate retries exactly like send().
function sendPhoto(cid, content, nonce, replyTo, path, cb) {
    content = emojize(String(content || "").replace(/^\s+/, "").replace(/\s+$/, ""));
    if (content.length > MAX_CONTENT) return cb(new BackendError(400, "too_long", "max " + MAX_CONTENT + " characters"));
    if (!/\.(jpe?g|png)$/i.test(path)) return cb(new BackendError(400, "bad_photo", "only JPEG and PNG pictures"));
    if (!E.upload) return cb(new BackendError(501, "not_supported", "this build can't send photos"));
    sendFile(cid, content, nonce, replyTo, path, "photo.jpg", E.upload, "you can't send pictures here", "bad_photo", cb);
}

// A recording (native VoiceRecorder) as an audio file. Discord only makes OGG/Opus into
// voice messages, which the phone can't encode: other clients show this as an audio
// file with a play button. Relay mode sends a real voice message instead.
function sendVoice(cid, nonce, replyTo, path, cb) {
    var ext = /\.(m4a|aac|amr|wav)$/i.exec(path);
    if (!ext) return cb(new BackendError(400, "bad_audio", "not a recording"));
    if (!E.uploadVoice) return cb(new BackendError(501, "not_supported", "this build can't send voice messages"));
    sendFile(cid, "", nonce, replyTo, path, "voice-message." + ext[1].toLowerCase(), E.uploadVoice,
             "you can't send voice messages here", "bad_audio", cb);
}

function sendFile(cid, content, nonce, replyTo, path, filename, upload, forbidden, badCode, cb) {
    if (!channelInfo(cid)) return cb(new BackendError(404, "unknown_channel"));
    if (!superProps && !applyIdentity()) return cb(new BackendError(503, "entropy_unavailable"));

    var t = now(), k;
    for (k in sends) if (own(sends, k) && t - sends[k].t > NONCE_TTL) delete sends[k];
    if (nonce && own(sends, nonce)) {
        var s = sends[nonce];
        if (s.done) return cb(null, s.msg);
        s.waiters.push(cb);
        return;
    }
    var wait = bucket.take();
    if (wait) {
        var e = new BackendError(429, "rate_limited");
        e.retryAfter = wait;
        return cb(e);
    }
    var entry = { t: t, done: false, msg: null, waiters: [cb] };
    if (nonce) sends[nonce] = entry;
    var payload = { content: expandMentions(cid, content), tts: false, flags: 0,
                    allowed_mentions: { parse: ["users"], replied_user: false },
                    attachments: [{ id: "0", filename: filename }] };
    if (nonce) {
        payload.nonce = nonce;
        payload.enforce_nonce = true;
    }
    if (replyTo) payload.message_reference = { message_id: String(replyTo), channel_id: cid, fail_if_not_exists: false };
    upload(API + "/channels/" + cid + "/messages", apiHeaders(), { payload_json: JSON.stringify(payload) },
           "files[0]", path, apiAnswer(function (err, m) {
        var w = entry.waiters;
        entry.waiters = [];
        if (!err && !(m && m.id)) err = new BackendError(502, "discord_error", "no message in Discord's answer");
        if (err) {
            if (nonce && sends[nonce] === entry) delete sends[nonce];
            if (err.status === 403) err = new BackendError(403, "forbidden", forbidden);
            // The file itself was refused on the phone (unreadable, not a picture).
            if (err.status === 502 && m && m.error === "bad_photo") err = new BackendError(400, badCode, m.detail || "");
            for (var i = 0; i < w.length; i++) w[i](err);
            return;
        }
        var msg = renderMsg(m);
        entry.done = true;
        entry.msg = msg;
        for (var j = 0; j < w.length; j++) w[j](null, msg);
    }));
}

function resetSession() {
    pendingGuilds = {};
    synced = {};
    floors = {};
    historyGen++;
    historyFetches = [];
    sends = {};
}

function accountSeen(uid) {
    var prev = E.kvGet("account_id");
    if (prev && prev !== uid) {
        sessionGen++;       // drop REST replies that still belong to the old account
        store.reset();
        resetSession();
        members = {};
        membersCount = 0;
        hub.reset();        // never replay the previous account's events
    }
    E.kvSet("account_id", uid);
}

// ==========================================================================
// Discord REST
// ==========================================================================

var superProps = "";

function superProperties(build) {
    var p = {
        os: "Windows", browser: "Chrome", device: "", system_locale: "en-US",
        has_client_mods: false, browser_user_agent: USER_AGENT, browser_version: CHROME + ".0.0.0",
        os_version: "10", referrer: "", referring_domain: "", referrer_current: "",
        referring_domain_current: "", release_channel: "stable", client_build_number: build,
        client_event_source: null, client_launch_id: launchId, client_app_state: "unfocused",
        client_heartbeat_session_id: heartbeatSessionId
    };
    return p;
}

var launchId = "";
var heartbeatSessionId = "";

function browserHeaders() {
    return {
        "User-Agent": USER_AGENT,
        "Origin": ORIGIN,
        "Referer": ORIGIN + "/channels/@me",
        "Accept-Language": "en-US,en;q=0.9",
        "Sec-CH-UA": '"Chromium";v="' + CHROME + '", "Google Chrome";v="' + CHROME + '", "Not_A Brand";v="99"',
        "Sec-CH-UA-Mobile": "?0",
        "Sec-CH-UA-Platform": '"Windows"',
        "Sec-Fetch-Dest": "empty",
        "Sec-Fetch-Mode": "cors",
        "Sec-Fetch-Site": "same-origin"
    };
}

// Build number: Discord's web client sends it everywhere. Looked up from discord.com
// once a day like discord.py-self does; the fallback keeps things working meanwhile.
var buildNumber = FALLBACK_BUILD;

function loadBuildNumber(cb) {
    var cached = parseInt(E.kvGet("build") || "", 10);
    var at = parseFloat(E.kvGet("build_at") || "0");
    if (cached > 0) buildNumber = cached;
    if (cached > 0 && now() - at < 86400000) return cb();
    E.http("GET", ORIGIN + "/login", { "Accept": "text/html" }, null, function (st, text) {
        var m = st === 200 && text ? /assets\/(sentry\.\w+)\.js/.exec(text) : null;
        if (!m) return cb();
        E.http("GET", "https://static.discord.com/assets/" + m[1] + ".js", { "Accept": "*/*" }, null,
               function (st2, js) {
            var b = st2 === 200 && js ? /buildNumber\D+(\d+)"/.exec(js) : null;
            if (b) {
                buildNumber = parseInt(b[1], 10);
                E.kvSet("build", String(buildNumber));
                E.kvSet("build_at", String(now()));
            }
            cb();
        });
    });
}

function applyIdentity() {
    if (!launchId) launchId = uuid4();
    if (!heartbeatSessionId) heartbeatSessionId = uuid4();
    if (!launchId || !heartbeatSessionId) return false;
    superProps = base64(utf8(JSON.stringify(superProperties(buildNumber))), false);
    return true;
}

// cb(err, data). err: BackendError (+ retryAfter on 429)
function apiHeaders() {
    return {
        "Authorization": token,
        "Accept": "*/*",
        "X-Super-Properties": superProps,
        "X-Discord-Locale": "en-US",
        "X-Debug-Options": "bugReporterEnabled"
    };
}

function api(method, path, body, cb) {
    if (!token) return later(function () { cb(new BackendError(409, "signed_out")); });
    if (!superProps && !applyIdentity())
        return later(function () { cb(new BackendError(503, "entropy_unavailable")); });
    var headers = apiHeaders();
    var data = null;
    if (body !== null && body !== undefined) {
        headers["Content-Type"] = "application/json";
        data = JSON.stringify(body);
    }
    E.http(method, API + path, headers, data, apiAnswer(cb));
}

// Discord's answer -> cb(err, json), the same for every kind of request.
function apiAnswer(cb) {
    var gen = sessionGen;            // an account switch or shutdown ends this request
    var sentWith = token;
    return function (status, text, retryAfter) {
        if (gen !== sessionGen) return;          // another account is signed in now
        var json = null;
        try { json = text ? JSON.parse(text) : null; } catch (e) {}
        if (status >= 200 && status < 300) return cb(null, json);
        if (status === 401 && sentWith === token) tokenRejected("Discord rejected the token");
        var err;
        if (status === 0) err = new BackendError(502, "discord_unreachable", "can't reach Discord");
        else if (status === 429) {
            err = new BackendError(429, "rate_limited");
            err.retryAfter = (json && json.retry_after) || parseFloat(retryAfter) || 2;
        } else if (status === 403) err = new BackendError(403, "forbidden", json && json.message ? json.message : "");
        else if (status === 404) err = new BackendError(404, "not_found", json && json.message ? json.message : "");
        else if (status === 401) err = new BackendError(409, "signed_out", "Discord rejected the token");
        else err = new BackendError(502, "discord_error",
                                    clip(json && json.message ? json.message : "HTTP " + status, 200));
        if (json && json.captcha_key) err.captcha = true;
        cb(err, json);
    };
}

function noteHistoryReaction(cid, mid) {
    for (var i = 0; i < historyFetches.length; i++) {
        var fetch = historyFetches[i];
        if (fetch.cid === cid && (!fetch.before || sfCmp(mid, fetch.before) < 0))
            fetch.changed[mid] = (fetch.changed[mid] || 0) + 1;
    }
}

// Newest `limit` messages (before `before`), rendered, oldest first.
function history(cid, limit, before, cb, retried) {
    var gen = historyGen, account = sessionGen;
    var fetch = { cid: cid, before: before, changed: {}, edits: {} };
    var finished = false;
    historyFetches.push(fetch);

    function untrack() {
        var index = historyFetches.indexOf(fetch);
        if (index >= 0) historyFetches.splice(index, 1);
    }

    function finish(err, page, count, oldest) {
        if (finished) return;
        finished = true;
        untrack();
        cb(err, page, count, oldest);
    }

    function stale(err) {
        if (finished) return true;
        if (account !== sessionGen) {
            // apiAnswer can sign us out while processing this very request's 401.
            if (err && err.code === "signed_out") finish(err);
            return true;
        }
        if (gen === historyGen) return false;
        finish(new BackendError(409, "history_changed", "connection changed; reload messages"));
        return true;
    }

    function reconcile(page, count, oldest, rounds) {
        var dirty = [], out = [];
        for (var i = 0; i < page.length; i++) {
            var msg = page[i];
            if (!msg || wasDeleted(cid, msg.id)) continue;
            if (fetch.changed[msg.id]) dirty.push(i);
            var edit = fetch.edits[msg.id];
            if (edit) {
                var reactions = msg.reactions;
                msg = copyMsg(edit);
                msg.reactions = reactions;
            }
            out.push(msg);
        }
        if (!dirty.length) return finish(null, out, count, oldest);
        if (rounds >= 3)
            return finish(new BackendError(502, "discord_error", "reactions changed while loading history"));

        // A page may already include the gateway event. Get a new snapshot of
        // just the affected messages; never apply those deltas to the page.
        var remaining = dirty.length, failed = false;
        function refresh(index) {
            var msg = page[index], revision = fetch.changed[msg.id];
            // User sessions fetch one message through the channel history route.
            var path = "/channels/" + cid + "/messages?limit=1&around=" + msg.id;
            api("GET", path, null, function (err, list) {
                if (failed || stale(err)) return;
                var raw = list && list[0];
                if (wasDeleted(cid, msg.id)) page[index] = null;
                else if (err || !raw || String(raw.id) !== msg.id) {
                    failed = true;
                    return finish(err || new BackendError(502, "discord_error", "missing history message"));
                } else if (fetch.changed[msg.id] === revision) {
                    page[index] = renderMsg(raw);
                    delete fetch.changed[msg.id];
                }
                if (--remaining === 0) reconcile(page, count, oldest, rounds + 1);
            });
        }
        for (var j = 0; j < dirty.length; j++) refresh(dirty[j]);
    }

    var path = "/channels/" + cid + "/messages?limit=" + limit + (before ? "&before=" + before : "");
    api("GET", path, null, function (err, list) {
        if (stale(err)) return;
        if (err) {
            if (err.status === 429 && !retried && err.retryAfter <= 5) {
                untrack();
                return E.setTimeout(function () {
                    if (!stale()) history(cid, limit, before, cb, true);
                }, err.retryAfter * 1000 + 100);
            }
            if (err.status === 403) err = new BackendError(403, "forbidden", "you can't read this channel's history");
            return finish(err);
        }
        var out = [];
        list = list || [];
        var oldest = null;
        for (var i = list.length - 1; i >= 0; i--) {
            var id = String(list[i].id);
            if (oldest === null || sfCmp(id, oldest) < 0) oldest = id;
            // A delete that raced this fetch wins: never store or return the old copy.
            if (wasDeleted(cid, id)) continue;
            out.push(renderMsg(list[i]));
        }
        out.sort(function (a, b) { return sfCmp(a.id, b.id); });
        reconcile(out, list.length, oldest, 0);
    });
}

function daysSince2015() {
    return Math.floor((now() - Date.UTC(2015, 0, 1)) / 86400000 + 0.5);
}

function ack(cid, mid) {
    api("POST", "/channels/" + cid + "/messages/" + mid + "/ack",
        { token: ackToken, last_viewed: daysSince2015() }, function (err, d) {
        if (err) E.log("direct: ack failed: " + err.code);
        else if (d && d.token !== undefined) ackToken = d.token;
    });
}

function typing(cid, cb) {
    if (!channelInfo(cid)) return cb(new BackendError(404, "unknown_channel"));
    api("POST", "/channels/" + cid + "/typing", null, function () { cb(null); });
}

// core.Relay._own_message: edit and delete act only on the user's own messages we've seen.
function ownMessage(cid, mid) {
    if (!channelInfo(cid)) throw new BackendError(404, "unknown_channel");
    var msg = store.get(cid, mid);
    if (!msg) throw new BackendError(404, "unknown_message");
    if (!msg.mine) throw new BackendError(403, "not_yours", "you can only change your own messages");
    return msg;
}

function messagePath(cid, mid) { return "/channels/" + cid + "/messages/" + mid; }

function editMessage(cid, mid, content, cb) {
    content = emojize(String(content || "").replace(/^\s+/, "").replace(/\s+$/, ""));
    if (!content) return cb(new BackendError(400, "empty_message"));
    if (content.length > MAX_CONTENT) return cb(new BackendError(400, "too_long", "max " + MAX_CONTENT + " characters"));
    ownMessage(cid, mid);
    var wait = bucket.take();
    if (wait) {
        var e = new BackendError(429, "rate_limited");
        e.retryAfter = wait;
        return cb(e);
    }
    api("PATCH", messagePath(cid, mid),
        { content: expandMentions(cid, content), allowed_mentions: { parse: ["users"], replied_user: false } },
        function (err, m) {
        if (err) {
            if (err.status === 403) err = new BackendError(403, "forbidden", "you can't edit this message");
            return cb(err);
        }
        var msg = renderMsg(m);
        var held = store.get(cid, mid);
        if (held) msg.reactions = held.reactions || [];
        ingestEdit(msg);
        cb(null, msg);
    });
}

function deleteMessage(cid, mid, cb) {
    ownMessage(cid, mid);
    api("DELETE", messagePath(cid, mid), null, function (err) {
        if (err && err.status !== 404) {          // 404: already gone, which is what was asked
            if (err.status === 403) err = new BackendError(403, "forbidden", "you can't delete this message");
            return cb(err);
        }
        ingestDelete(cid, mid);
        cb(null);
    });
}

function react(cid, mid, emoji, on, cb) {
    if (!EMOJI_KEY_RE.test(emoji)) throw new BackendError(400, "bad_emoji");
    if (!channelInfo(cid)) throw new BackendError(404, "unknown_channel");
    if (!store.get(cid, mid)) throw new BackendError(404, "unknown_message");
    // The gateway's MESSAGE_REACTION_ADD/REMOVE echo updates the message.
    api(on ? "PUT" : "DELETE",
        messagePath(cid, mid) + "/reactions/" + encodeURIComponent(emoji) + "/@me?location=Message&type=0",
        null, function (err) {
        if (err && err.status === 403) err = new BackendError(403, "forbidden", "you can't react here");
        cb(err || null);
    });
}

// Discord's own forward (Message.forward): a message whose reference has type 1. Counted
// against the send limit, and a nonce de-duplicates retries like send().
function forward(cid, mid, to, nonce, cb) {
    if (!channelInfo(to)) return cb(new BackendError(404, "unknown_channel"));
    var t = now(), k;
    for (k in sends) if (own(sends, k) && t - sends[k].t > NONCE_TTL) delete sends[k];
    var s = nonce && own(sends, nonce) ? sends[nonce] : null;
    if (s && s.done) {
        if (s.msg.channel !== to && !channelInfo(s.msg.channel))
            return cb(new BackendError(404, "unknown_channel"));
        return cb(null, s.msg);
    }
    if (s) {
        s.waiters.push(cb);
        return;
    }
    // A repeated nonce got its answer above, even if the source has since become unreadable.
    if (!channelInfo(cid)) return cb(new BackendError(404, "unknown_channel"));
    var wait = bucket.take();
    if (wait) {
        var e = new BackendError(429, "rate_limited");
        e.retryAfter = wait;
        return cb(e);
    }
    var entry = { t: t, done: false, msg: null, waiters: [cb] };
    if (nonce) sends[nonce] = entry;
    var src = channels[cid];
    var ref = { type: 1, message_id: String(mid), channel_id: cid, fail_if_not_exists: true };
    if (src && src.guild && src.guild !== DM_GUILD) ref.guild_id = src.guild;
    var body = { content: "", tts: false, flags: 0, message_reference: ref };
    if (nonce) {
        body.nonce = nonce;
        body.enforce_nonce = true;
    }
    api("POST", "/channels/" + to + "/messages", body, function (err, m) {
        var w = entry.waiters;
        entry.waiters = [];
        if (err) {
            if (nonce && sends[nonce] === entry) delete sends[nonce];
            if (err.status === 404) err = new BackendError(404, "unknown_message");
            else if (err.status === 403) err = new BackendError(403, "forbidden", "you can't send messages there");
            for (var i = 0; i < w.length; i++) w[i](err);
            return;
        }
        var msg = renderMsg(m);
        entry.done = true;
        entry.msg = msg;
        for (var j = 0; j < w.length; j++) w[j](null, msg);
    });
}

// ---- status (Client.change_presence): saved in the account's settings proto, like the
// official clients, so it sticks across sessions and devices.

// PreloadedUserSettings { status (11): StatusSettings { status (1): StringValue { value (1) } } }
var STATUS_PATH = [11, 1, 1];

function statusProto(s) {
    var b = utf8(s), n = b.length;
    return base64([0x5a, n + 4, 0x0a, n + 2, 0x0a, n].concat(b));
}

function pbVarint(b, p) {
    var v = 0, mul = 1, c;
    do {
        if (p.i >= p.end || mul > 72057594037927936) return -1;
        c = b[p.i++];
        v += (c & 127) * mul;
        mul *= 128;
    } while (c & 128);
    return v;
}

// The first length-delimited field `field` in b[start, end), as {s, e}; null if absent.
function pbFind(b, start, end, field) {
    var p = { i: start, end: end };
    while (p.i < end) {
        var key = pbVarint(b, p);
        if (key < 0) return null;
        var wt = key % 8, f = Math.floor(key / 8);
        if (wt === 0) {
            if (pbVarint(b, p) < 0) return null;
        } else if (wt === 1) p.i += 8;
        else if (wt === 5) p.i += 4;
        else if (wt === 2) {
            var len = pbVarint(b, p);
            if (len < 0 || p.i + len > end) return null;
            if (f === field) return { s: p.i, e: p.i + len };
            p.i += len;
        } else return null;
    }
    return null;
}

function statusFromProto(b64) {
    var b = unbase64(b64), r = { s: 0, e: b.length };
    for (var k = 0; k < STATUS_PATH.length; k++) {
        r = pbFind(b, r.s, r.e, STATUS_PATH[k]);
        if (!r) return null;
    }
    var s = "";
    for (var i = r.s; i < r.e && i - r.s < 16; i++) s += String.fromCharCode(b[i]);
    return own(STATUSES, s) ? s : null;
}

function noteStatus(s) {
    if (!s || s === myStatus) return;
    myStatus = s;
    hub.publish("presence", { status: s });
}

function sendPresence(s) {
    if (gw.state === "open") gwSend({ op: 3, d: { status: s, since: 0, activities: [], afk: false } });
}

function setStatus(s, cb) {
    if (!own(STATUSES, s)) throw new BackendError(400, "bad_status", "one of online, idle, dnd, invisible");
    var revision = statusRevision;
    api("PATCH", "/users/@me/settings-proto/1", { settings: statusProto(s) }, function (err) {
        if (err) return cb(err);
        if (revision !== statusRevision) return cb(null, myStatus);
        sendPresence(s);
        noteStatus(s);
        cb(null, s);
    });
}

// ---- mentions inbox and pins (core.Relay.mentions / pins)

function whereLabel(ch) {
    if (ch.kind === "dm") return "@" + ch.name;
    if (ch.kind === "group") return ch.name;
    var g = guilds[ch.guild];
    return "#" + ch.name + (g && g.name ? " \u00b7 " + g.name : "");
}

function mentions(before, limit, cb) {
    limit = Math.max(1, Math.min(MENTIONS_MAX, limit || 25));
    api("GET", "/users/@me/mentions?limit=" + limit + "&roles=true&everyone=true" + (before ? "&before=" + before : ""),
        null, function (err, list) {
        if (err) return cb(err);
        list = list instanceof Array ? list : [];
        var out = [];
        for (var i = 0; i < list.length; i++) {
            var ch = list[i] ? channelInfo(list[i].channel_id) : null;
            if (!ch) continue;           // a channel we don't show
            var msg = renderMsg(list[i]);
            msg.where = whereLabel(ch);
            out.push(msg);
        }
        // `next`: the last ping Discord returned, shown or not (see the relay's mentions).
        var last = list.length ? list[list.length - 1] : null;
        cb(null, { messages: out, more: list.length >= limit, next: last && last.id ? String(last.id) : "" });
    });
}

function pins(cid, cb) {
    if (!channelInfo(cid)) throw new BackendError(404, "unknown_channel");
    api("GET", "/channels/" + cid + "/messages/pins?limit=50", null, function (err, res) {
        if (err) {
            if (err.status === 403) err = new BackendError(403, "forbidden", "you can't see this channel's pins");
            return cb(err);
        }
        var items = res && res.items instanceof Array ? res.items : [], out = [];
        for (var i = 0; i < items.length; i++)
            if (items[i] && items[i].message) out.push(renderMsg(items[i].message));
        cb(null, { channel: cid, messages: out });
    });
}

// React picker: the channel's server's own emoji (render.emoji_choices). The gateway's
// copy is dropped in wire.c to save memory, so ask Discord when the picker opens.
var EMOJI_NAME_RE = /^[A-Za-z0-9_~]{1,32}$/;
var MAX_SERVER_EMOJIS = 500;

function emojiChoices(raw) {
    var out = [], list = raw instanceof Array ? raw : [];
    for (var i = 0; i < list.length; i++) {
        var e = list[i] || {};
        var name = String(e.name || ""), eid = String(e.id || "");
        if (e.available === false || !EMOJI_NAME_RE.test(name) || !/^\d{1,20}$/.test(eid)) continue;
        out.push({ key: name + ":" + eid, label: ":" + name + ":", animated: !!e.animated });
    }
    out.sort(function (a, b) {
        var la = a.label.toLowerCase(), lb = b.label.toLowerCase();
        if (la !== lb) return la < lb ? -1 : 1;
        return a.key < b.key ? -1 : a.key > b.key ? 1 : 0;
    });
    return out.slice(0, MAX_SERVER_EMOJIS);
}

function serverEmojis(cid, cb) {
    var info = channelInfo(cid);
    if (!info) throw new BackendError(404, "unknown_channel");
    if (info.guild === DM_GUILD) return cb(null, { channel: cid, emojis: [] });
    api("GET", "/guilds/" + info.guild + "/emojis", null, function (err, res) {
        if (err) return cb(err);
        cb(null, { channel: cid, emojis: emojiChoices(res) });
    });
}

// GIF picker: Discord's own Tenor search, or trending for an empty query.
function gifs(query, cb) {
    query = String(query || "").replace(/\s+/g, " ").replace(/^ | $/g, "").substring(0, 80);
    var qs = "media_format=mp4&provider=tenor&locale=en-US";
    var path = query ? "/gifs/search?q=" + encodeURIComponent(query) + "&" + qs : "/gifs/trending-gifs?" + qs;
    api("GET", path, null, function (err, res) {
        if (err) return cb(err);
        var list = res instanceof Array ? res : [], out = [];
        for (var i = 0; i < list.length && i < 30; i++) {
            var g = list[i] ? gifResult(list[i]) : null;
            if (g) out.push(g);
        }
        cb(null, { query: query, gifs: out });
    });
}

// ==========================================================================
// Gateway (discord.py-self's DiscordWebSocket, the parts a quiet client needs)
// ==========================================================================

var gw = {
    state: "idle",             // idle | connecting | open | closing
    seq: null,
    sessionId: null,
    resumeUrl: null,
    interval: 41250,
    beatTimer: null,
    acked: true,
    retry: 0,
    reconnectTimer: null,
    closeWatch: null,
    resuming: false,
    halted: ""                 // why automatic reconnects stopped; "" while they run
};

function gwConnect() {
    if (!token || gw.state !== "idle") return;
    E.clearTimeout(gw.reconnectTimer);
    if (gw.halted) {           // every explicit connect is a fresh try
        gw.halted = "";
        hub.publish("status", { ready: false });   // clears "stopped" on the phone
    }
    if (!superProps && !applyIdentity()) {
        gw.reconnectTimer = E.setTimeout(gwConnect, 1000);
        return;
    }
    gw.state = "connecting";
    var base = gw.sessionId && gw.resumeUrl ? gw.resumeUrl.replace(/\/+$/, "") : GATEWAY;
    E.gw.open(base + GATEWAY_QUERY, ORIGIN);
}

function gwSend(obj) { E.gw.send(JSON.stringify(obj)); }

function gwOpened() {
    if (gw.state !== "connecting") return;
    gw.state = "open";
}

function stopBeat() {
    if (gw.beatTimer) E.clearTimeout(gw.beatTimer);
    gw.beatTimer = null;
}

function beat(first) {
    stopBeat();
    gw.beatTimer = E.setTimeout(function () {
        if (gw.state !== "open") return;
        if (!gw.acked) {                       // zombie connection: reconnect and resume
            E.log("direct: heartbeat not acknowledged, reconnecting");
            gwDrop(4000);
            return;
        }
        gw.acked = false;
        gwSend({ op: 1, d: gw.seq });
        beat(false);
    }, first ? Math.floor(gw.interval * Math.random()) : gw.interval);
}

function identify() {
    var props = superProperties(buildNumber);
    props.is_fast_connect = false;
    props.latest_headless_tasks = [];
    props.latest_headless_task_run_seconds_before = null;
    props.gateway_connect_reasons = "AppSkeleton";
    gwSend({ op: 2, d: {
        token: token, capabilities: CAPABILITIES, properties: props,
        presence: { status: "unknown", since: 0, activities: [], afk: false },
        compress: false, client_state: { guild_versions: {} }
    } });
}

function gwMessage(text) {
    // A socket can deliver a queued frame after logout/shutdown closed it. Only the
    // live session may change state (READY included).
    if (gw.state !== "open") return;
    var p;
    try { p = JSON.parse(text); } catch (e) { E.log("direct: bad gateway frame"); return; }
    if (p.s !== null && p.s !== undefined) gw.seq = p.s;
    switch (p.op) {
    case 10:
        gw.interval = p.d.heartbeat_interval;
        gw.acked = true;
        beat(true);
        if (gw.sessionId && gw.seq !== null) {
            gw.resuming = true;
            gwSend({ op: 6, d: { token: token, session_id: gw.sessionId, seq: gw.seq } });
        } else {
            gw.resuming = false;
            identify();
        }
        break;
    case 11:
        gw.acked = true;
        break;
    case 1:
        gwSend({ op: 1, d: gw.seq });
        break;
    case 7:
        gwDrop(4000);
        break;
    case 9:
        if (!p.d) { gw.sessionId = null; gw.seq = null; }
        gwDrop(4000, 1000 + Math.floor(Math.random() * 4000));
        break;
    case 0:
        try {
            dispatch(p.t, p.d);
        } catch (e) {
            E.log("direct: " + p.t + " handler failed: " + e);
        }
        break;
    }
}

// Close our side; gwClosed() reconnects. delay: ms before the next attempt.
function gwDrop(code, delay) {
    if (gw.state === "idle" || gw.state === "closing") return;
    gw.state = "closing";
    gw.nextDelay = delay || 500;
    stopBeat();
    E.gw.close(code);
    E.clearTimeout(gw.closeWatch);
    gw.closeWatch = E.setTimeout(function () {   // the close handshake never finished
        if (gw.state === "closing") gwClosed(-2, "close timeout");
    }, 5000);
}

function gwClosed(code, reason) {
    if (gw.state === "idle") return;
    var deliberate = gw.state === "closing";
    E.clearTimeout(gw.closeWatch);
    stopBeat();
    gw.state = "idle";
    if (ready) {
        ready = false;
        hub.publish("status", { ready: false });
    }
    if (!token) return;
    if (code === 4004) return tokenRejected("Discord rejected the token");
    if (code >= 4010 && code <= 4014) {
        E.log("direct: gateway refused us (" + code + " " + reason + ")");
        return tokenRejected("Discord closed the session (" + code + ")");
    }
    if (code === 4007 || code === 4009) { gw.sessionId = null; gw.seq = null; }
    if (code === 1009) {
        // A message too big for this phone: the same READY (or replayed event) comes
        // back on every retry, and each retry without a session is a fresh IDENTIFY,
        // which Discord caps per day. Wait for the app to ask again (/bootstrap).
        gw.halted = "message too big (" + reason + ")";
        E.log("direct: gateway closed (1009 " + reason + "), not retrying on a timer");
        hub.publish("status", { ready: false, stopped: gw.halted });
        flushBootstrapWaiters();   // a launch waiting for READY hears "stopped" now
        return;
    }
    var delay;
    if (deliberate) delay = gw.nextDelay || 500;
    else {
        var steps = [1000, 2000, 4000, 8000, 15000, 30000];
        delay = steps[Math.min(gw.retry, steps.length - 1)];
        gw.retry++;
        E.log("direct: gateway closed (" + code + " " + reason + "), retrying in " + delay + " ms");
    }
    gw.reconnectTimer = E.setTimeout(gwConnect, delay);
}

function gwStop() {
    E.clearTimeout(gw.reconnectTimer);
    E.clearTimeout(gw.closeWatch);
    stopBeat();
    // Idle first: a socket that reports "closed" synchronously must not look like a
    // dropped connection to gwClosed (which would schedule a reconnect).
    var open = gw.state !== "idle";
    gw.state = "idle";
    if (open) E.gw.close(1000);
    gw.sessionId = null;
    gw.seq = null;
    gw.resumeUrl = null;
    gw.halted = "";
}

// Guild subscriptions (op 37): without them Discord leaves out messages and typing
// from bigger servers. Every guild gets typing; the open channel's guild also gets
// that channel, the way the web client subscribes to what's on screen.
function subscribeAll() {
    var subs = {}, any = false;
    for (var gid in guilds) {
        if (!own(guilds, gid) || guilds[gid].unavailable) continue;
        subs[gid] = { typing: true, threads: false, activities: false, member_updates: false };
        var cid = subscribed[gid];
        if (cid && channels[cid]) { subs[gid].channels = {}; subs[gid].channels[cid] = [[0, 99]]; }
        any = true;
    }
    if (any && gw.state === "open") gwSend({ op: 37, d: { subscriptions: subs } });
}

function subscribeChannel(cid) {
    var ch = channels[cid];
    if (!ch || ch.guild === DM_GUILD || !readable(ch) || subscribed[ch.guild] === cid) return;
    subscribed[ch.guild] = cid;
    if (gw.state !== "open" || !ready) return;
    var s = {};
    s[ch.guild] = { typing: true, threads: false, activities: false, member_updates: false, channels: {} };
    s[ch.guild].channels[cid] = [[0, 99]];
    gwSend({ op: 37, d: { subscriptions: s } });
}

function onReady(d) {
    me = d.user;
    users = {};
    statusRevision++;
    myStatus = (d.user_settings_proto && statusFromProto(d.user_settings_proto)) || "online";
    rememberUser(me);
    if (d.auth_token) saveToken(d.auth_token);   // Discord rotated it
    accountSeen(me.id);
    gw.sessionId = d.session_id;
    gw.resumeUrl = d.resume_gateway_url || null;
    gw.retry = 0;
    var i, j, us = d.users || [];
    for (i = 0; i < us.length; i++) rememberUser(us[i]);
    guilds = {};
    channels = {};
    acked = {};
    var merged = d.merged_members || [];
    var gs = d.guilds || [];
    for (i = 0; i < gs.length; i++) {
        var mm = merged[i] || [];
        for (j = 0; j < mm.length; j++)
            if (mm[j].user_id === me.id) rememberMember(gs[i].id, me.id, mm[j]);
        addGuild(gs[i]);
    }
    var pcs = d.private_channels || [];
    for (i = 0; i < pcs.length; i++) addChannel(pcs[i]);
    var rs = d.read_state ? (d.read_state.entries || d.read_state) : [];
    for (i = 0; i < rs.length; i++) {
        var e = rs[i];
        if (e && e.id && e.last_message_id && (e.read_state_type === undefined || e.read_state_type === 0))
            acked[e.id] = String(e.last_message_id);
    }
    var again = everReady;
    everReady = true;
    resetSession();
    ready = true;
    // A new session after an old one ended: events in between are lost, so phones
    // must reload (a new epoch makes their long-poll answer reset:true).
    if (again) hub.reset();
    hub.publish("status", { ready: true });
    hub.publish("tree", {});
    subscribeAll();
    flushBootstrapWaiters();
}

function dispatch(t, d) {
    var ch, i;
    switch (t) {
    case "READY":
        onReady(d);
        break;
    case "READY_SUPPLEMENTAL":
        var mm = d.merged_members || [], gs = d.guilds || [], learned = false;
        for (i = 0; i < mm.length; i++) {
            for (var j = 0; j < (mm[i] || []).length; j++) {
                var m = mm[i][j];
                if (me && m.user_id === me.id && gs[i] && guilds[gs[i].id] && !guilds[gs[i].id].member) {
                    rememberMember(gs[i].id, me.id, m);
                    learned = true;
                }
            }
        }
        if (learned) hub.publish("tree", {});
        break;
    case "RESUMED":
        gw.retry = 0;
        ready = true;
        hub.publish("status", { ready: true });
        break;
    case "GUILD_CREATE":
        delete pendingGuilds[d.id];
        if (me && d.members) {
            for (i = 0; i < d.members.length; i++)
                if (d.members[i].user && d.members[i].user.id === me.id) rememberMember(d.id, me.id, d.members[i]);
        }
        if (me && !memberOf(d.id, me.id)) {
            fetchSelfMember(d);      // roles first: the channel tree needs them
            break;
        }
        addGuild(d);
        hub.publish("tree", {});
        subscribeAll();
        break;
    case "GUILD_UPDATE":
        if (guilds[d.id]) {
            d.channels = undefined;
            addGuild(d);
            hub.publish("tree", {});
        }
        break;
    case "GUILD_DELETE":
        delete pendingGuilds[d.id];
        if (d.unavailable && guilds[d.id]) guilds[d.id].unavailable = true;
        else {
            removeGuild(d.id);
        }
        hub.publish("tree", {});
        break;
    case "CHANNEL_CREATE":
    case "CHANNEL_UPDATE":
        addChannel(d);
        hub.publish("tree", {});
        break;
    case "CHANNEL_DELETE":
        delete channels[d.id];
        for (var sg in subscribed)
            if (own(subscribed, sg) && subscribed[sg] === d.id) delete subscribed[sg];
        hub.publish("tree", {});
        break;
    case "GUILD_ROLE_CREATE":
    case "GUILD_ROLE_UPDATE":
        if (guilds[d.guild_id] && d.role) {
            var r = d.role, g = guilds[d.guild_id];
            g.roles[r.id] = { name: r.name, color: r.color || 0, position: r.position || 0, perms: low32(r.permissions) };
            if (r.id === g.id) g.everyone = g.roles[r.id].perms;
            hub.publish("tree", {});
        }
        break;
    case "GUILD_ROLE_DELETE":
        if (guilds[d.guild_id]) {
            delete guilds[d.guild_id].roles[d.role_id];
            hub.publish("tree", {});
        }
        break;
    case "GUILD_MEMBER_UPDATE":
        if (d.user) {
            rememberUser(d.user);
            rememberMember(d.guild_id, d.user.id, d);
            if (me && d.user.id === me.id) hub.publish("tree", {});
        }
        break;
    case "MESSAGE_CREATE":
        ch = channels[d.channel_id];
        if (!ch) break;
        ch.last = sfMax(ch.last, d.id);
        if (readable(ch)) ingest(renderMsg(d));
        break;
    case "MESSAGE_UPDATE":
        ch = channels[d.channel_id];
        if (ch && d.author && readable(ch)) {
            var upd = renderMsg(d);
            if (d.reactions === undefined) {       // an update that doesn't carry them keeps them
                var held = store.get(d.channel_id, d.id);
                if (held) upd.reactions = held.reactions || [];
            }
            for (i = 0; i < historyFetches.length; i++) {
                var fetch = historyFetches[i];
                if (fetch.cid === d.channel_id && (!fetch.before || sfCmp(d.id, fetch.before) < 0))
                    fetch.edits[d.id] = upd;
            }
            if (d.reactions !== undefined) noteHistoryReaction(d.channel_id, d.id);
            ingestEdit(upd);
        }
        break;
    case "MESSAGE_DELETE":
        if (channels[d.channel_id]) ingestDelete(d.channel_id, d.id);
        break;
    case "USER_SETTINGS_PROTO_UPDATE":      // changed on another device
        if (d.settings && d.settings.type === 1 && d.settings.proto) {
            var status = statusFromProto(d.settings.proto);
            if (status) {
                statusRevision++;
                if (status !== myStatus) sendPresence(status);
                noteStatus(status);
            }
        }
        break;
    case "MESSAGE_REACTION_ADD":
    case "MESSAGE_REACTION_REMOVE":
        if (channels[d.channel_id] && d.emoji)
            ingestReaction(d.channel_id, d.message_id, reactionEntry(d.emoji.name, d.emoji.id, 1, false),
                           t === "MESSAGE_REACTION_ADD" ? 1 : -1, !!(me && d.user_id === me.id));
        break;
    case "MESSAGE_REACTION_REMOVE_ALL":
        if (channels[d.channel_id]) ingestReactionClear(d.channel_id, d.message_id, null);
        break;
    case "MESSAGE_REACTION_REMOVE_EMOJI":
        if (channels[d.channel_id] && d.emoji) {
            var gone = reactionEntry(d.emoji.name, d.emoji.id, 1, false);
            if (gone) ingestReactionClear(d.channel_id, d.message_id, gone.key);
        }
        break;
    case "MESSAGE_DELETE_BULK":
        if (channels[d.channel_id])
            for (i = 0; i < (d.ids || []).length; i++) ingestDelete(d.channel_id, d.ids[i]);
        break;
    case "TYPING_START":
        ch = channels[d.channel_id];
        if (!ch || !readable(ch) || (me && d.user_id === me.id)) break;
        var who = d.member && d.member.user ? d.member.user : users[d.user_id];
        if (d.member) rememberMember(d.guild_id, d.user_id, d.member);
        hub.publish("typing", { channel: d.channel_id, user: (d.member && d.member.nick) || nameIn(ch.guild, who) || "someone",
                                user_id: d.user_id });
        break;
    case "MESSAGE_ACK":
        if (d.channel_id && d.message_id) {
            acked[d.channel_id] = sfMax(acked[d.channel_id], d.message_id);
            if (channels[d.channel_id]) readElsewhere(d.channel_id, d.message_id);
        }
        break;
    case "PASSIVE_UPDATE_V1":
    case "PASSIVE_UPDATE_V2":
        var up = d.updated_channels || d.channels || [];
        for (i = 0; i < up.length; i++) {
            ch = channels[up[i].id];
            if (ch && up[i].last_message_id && sfCmp(up[i].last_message_id, ch.last || "0") > 0) {
                ch.last = up[i].last_message_id;
                if (readable(ch)) publishUnread(ch.id);
            }
        }
        break;
    }
}

// ==========================================================================
// Account: token on the phone (direct mode's accepted trade-off), sign-in, sign-out
// ==========================================================================

var bootWaiters = [];

function flushBootstrapWaiters() {
    var w = bootWaiters;
    bootWaiters = [];
    for (var i = 0; i < w.length; i++) {
        E.clearTimeout(w[i].timer);
        w[i].cb();
    }
}

function looksLikeToken(t) {
    var parts = t.split(".");
    return parts.length === 3 && parts[0] !== "" && parts[1] !== "" && parts[2] !== "" &&
           t.length >= 50 && t.indexOf(" ") < 0;
}

function saveToken(t) {
    token = t;
    E.kvSet("token", t);
}

function signIn(t) {
    t = String(t).replace(/^\s+/, "").replace(/\s+$/, "");
    gwStop();
    sessionGen++;
    saveToken(t);
    me = null;
    users = {};
    guilds = {};
    channels = {};
    acked = {};
    members = {};
    membersCount = 0;
    subscribed = {};
    everReady = false;
    ready = false;
    ackToken = null;
    store.reset();          // the old account's cache and read markers are not ours
    resetSession();
    hub.reset();            // stale cursors must reset, not see the old account's events
    hub.publish("tree", {});
    gwConnect();
}

function signOut(revoke) {
    var old = token;
    gwStop();
    sessionGen++;
    if (revoke && old) {
        // Invalidate the token at Discord too: it was stored on this phone.
        var headers = { "Authorization": old, "Content-Type": "application/json" };
        if (superProps || applyIdentity()) headers["X-Super-Properties"] = superProps;
        E.http("POST", API + "/auth/logout", headers,
               JSON.stringify({ provider: null, voip_provider: null }), function () {});
    }
    token = "";
    E.kvSet("token", null);
    E.kvSet("account_id", null);
    me = null;
    myStatus = "online";
    users = {};
    guilds = {};
    channels = {};
    acked = {};
    members = {};
    membersCount = 0;
    subscribed = {};
    everReady = false;
    ready = false;
    store.reset();
    resetSession();
    hub.reset();            // no private messages from the ended session can be replayed
    flushBootstrapWaiters();
    hub.publish("status", { ready: false });
    hub.publish("tree", {});
}

// Discord said 401 / 4004: the token is dead (password change, "log out all devices",
// ban). Like the relay, delete it rather than keep retrying.
function tokenRejected(reason) {
    if (!token) return;
    E.log("direct: signing out: " + reason);
    signOut(false);
    // Not "done": a rejected token must leave the login page usable, with the reason.
    qrSet("failed", { error: reason });
}

// ==========================================================================
// QR sign-in (relay/symrelay/remote_auth.py), with the key made on the phone
// ==========================================================================

var qr = {
    state: "idle",            // idle | preparing | starting | qr | scanned | done | expired | cancelled | failed
    serial: 0,
    url: "",
    user: null,
    error: "",
    expiresAt: 0,
    beat: null,
    open: false
};

function qrSet(state, extra) {
    qr.state = state;
    if (state !== "qr") { qr.url = ""; E.setQrText(""); }
    if (extra && extra.error !== undefined) qr.error = extra.error;
    E.log("direct: QR sign-in: " + state);
}

function qrRunning() {
    return qr.state === "preparing" || qr.state === "starting" || qr.state === "qr" || qr.state === "scanned";
}

function qrPublic() {
    var out = { state: qr.state, serial: qr.serial };
    if (qr.user) out.user = qr.user.name;
    if (qr.error) out.error = qr.error;
    if (qr.state === "qr") out.expires_in = Math.max(0, Math.floor((qr.expiresAt - now()) / 1000));
    return out;
}

function qrStart() {
    if (qrRunning()) return;
    qr.serial++;
    qr.user = null;
    qr.error = "";
    if (!E.crypto.hasKey()) {
        // RSA-2048 keygen takes tens of seconds on an N8 (on a worker thread).
        qrSet("preparing");
        E.crypto.prepare();
        return;
    }
    qrConnect();
}

// native.raReady / raFailed, from DirectBackend.qml
function cryptoDone(ok, why) {
    if (qr.state !== "preparing") return;
    if (!ok) return qrSet("failed", { error: "Couldn't make a sign-in key (" + (why || "?") + ")." });
    qrConnect();
}

function qrConnect() {
    qrSet("starting");
    qr.open = true;
    E.ra.open(RA_GATEWAY, ORIGIN);
}

function qrStop() {
    if (qr.beat) E.clearTimeout(qr.beat);
    qr.beat = null;
    if (qr.open) E.ra.close(1000);
    qr.open = false;
}

function qrBeat() {
    qr.beat = E.setTimeout(function () {
        if (!qr.open) return;
        E.ra.send('{"op":"heartbeat"}');
        qrBeat();
    }, qr.interval);
}

function raOpened() {}

function raMessage(text) {
    if (!qr.open) return;          // a frame queued after sign-in ended or mode changed
    var msg;
    try { msg = JSON.parse(text); } catch (e) { return; }
    var c = E.crypto;
    if (msg.op === "hello") {
        qr.expiresAt = now() + (msg.timeout_ms || 120000);
        qr.interval = Math.floor((msg.heartbeat_interval || 41250) * 0.9);
        qrBeat();
        E.ra.send(JSON.stringify({ op: "init", encoded_public_key: c.publicKey() }));
    } else if (msg.op === "nonce_proof") {
        var proof = c.decryptB64Url(msg.encrypted_nonce || "");
        if (!proof) return qrFail("Sign-in handshake failed; try again.");
        E.ra.send(JSON.stringify({ op: "nonce_proof", nonce: proof }));
    } else if (msg.op === "pending_remote_init") {
        if (msg.fingerprint !== c.fingerprint()) return qrFail("Discord echoed a different key; try again.");
        qr.url = QR_PREFIX + msg.fingerprint;
        E.setQrText(qr.url);
        qr.state = "qr";
        E.log("direct: QR sign-in: qr");
    } else if (msg.op === "pending_ticket") {
        var payload = c.decryptText(msg.encrypted_user_payload || "");
        var parts = payload.split(":");
        if (parts.length >= 4)
            qr.user = { id: parts[0], discriminator: parts[1], avatar: parts[2] === "0" ? null : parts[2],
                        name: parts.slice(3).join(":") };
        qrSet("scanned");
    } else if (msg.op === "pending_login") {
        qrExchange(msg.ticket || "");
    } else if (msg.op === "cancel") {
        qrStop();
        qrSet("cancelled");
    }
}

function qrExchange(ticket) {
    if (!superProps && !applyIdentity())
        return qrFail("Secure randomness is not ready. Try signing in again.");
    var serial = qr.serial;
    E.http("POST", RA_TICKET, { "Content-Type": "application/json", "X-Super-Properties": superProps },
           JSON.stringify({ ticket: ticket }), function (status, text) {
        if (qr.serial !== serial) return;
        var d = null;
        try { d = JSON.parse(text); } catch (e) {}
        qrStop();
        if (status !== 200 || !d || !d.encrypted_token) {
            if (d && d.captcha_key)
                return qrSet("failed", { error: "Discord asked for a captcha. Sign in with a token instead (menu)." });
            return qrSet("failed", { error: "Discord refused the login (HTTP " + status + ")." });
        }
        var t = E.crypto.decryptText(d.encrypted_token);
        if (!t) return qrSet("failed", { error: "Couldn't read the token Discord sent." });
        E.crypto.forget();
        qrSet("done");
        signIn(t);
    });
}

function qrFail(why) {
    qrStop();
    qrSet("failed", { error: why });
}

function raClosed(code, reason) {
    var wasOpen = qr.open;
    qr.open = false;
    if (qr.beat) E.clearTimeout(qr.beat);
    qr.beat = null;
    if (!wasOpen) return;
    if (qr.state === "qr" || qr.state === "starting" || qr.state === "scanned") {
        if (code === -1) qrSet("failed", { error: "Couldn't reach Discord's login service (" + reason + ")." });
        else qrSet("expired", { error: code === 1000 || code === 4003 ? "" : "closed " + code });
    }
}

// ==========================================================================
// The relay's HTTP API, in process (relay/symrelay/api.py)
// ==========================================================================

function errBody(e) {
    var b = { error: e.code };
    if (e.detail) b.detail = e.detail;
    if (e.retryAfter !== undefined) b.retry_after = e.retryAfter;
    return b;
}

function intParam(v) {
    if (v === undefined || v === null || v === "") return null;
    v = String(v);
    if (!/^\d{1,20}$/.test(v)) throw new BackendError(400, "bad_param");
    return v.replace(/^0+(?=\d)/, "");
}

// cb(status, data) is always called later, never from inside request().
function request(method, path, body, cb, timeoutMs) {
    var finished = false, inner = null;
    var guard = E.setTimeout(function () { reply(0, null); }, timeoutMs || 30000);
    function reply(status, data) {
        if (finished) return;
        finished = true;
        E.clearTimeout(guard);
        later(function () { cb(status, data); });
    }
    function done(err, data) {
        if (err) reply(err.status || 500, errBody(err));
        else reply(200, data);
    }
    var handle = {
        abort: function () {
            finished = true;
            E.clearTimeout(guard);
            if (inner && inner.abort) inner.abort();
        }
    };
    try {
        inner = route(method, parseQuery(path), body || {}, done);
    } catch (e) {
        if (e instanceof BackendError) done(e);
        else {
            E.log("direct: " + method + " " + path + " failed: " + e);
            reply(500, { error: "internal" });
        }
    }
    return handle;
}

function needSignIn() {
    if (!token) throw new BackendError(409, "signed_out");
}

function route(method, p, body, done) {
    var q = p.q;
    var key = method + " " + p.path;
    switch (key) {
    case "GET /health":
        done(null, { ok: true, app: "symrelay", version: VERSION, auth_required: false, authed: true,
                     ready: ready, stopped: gw.halted, me: meInfo(), epoch: hub.epoch, seq: hub.seq, direct: true });
        return null;
    case "GET /bootstrap":
        // After a 1009 the gateway waits for the app: launch or resync tries once more.
        if (token && gw.halted && gw.state === "idle") gwConnect();
        if (token && !everReady) {
            // Launch: answer once the gateway's first READY is in (or give up waiting),
            // so the phone gets the real server list instead of an empty one.
            var w = { cb: function () { done(null, bootstrapData()); }, timer: null };
            w.timer = E.setTimeout(function () {
                var i = bootWaiters.indexOf(w);
                if (i >= 0) { bootWaiters.splice(i, 1); w.cb(); }
            }, READY_WAIT);
            bootWaiters.push(w);
            if (gw.state === "idle") gwConnect();
            return { abort: function () {
                var i = bootWaiters.indexOf(w);
                if (i >= 0) bootWaiters.splice(i, 1);
                E.clearTimeout(w.timer);
            } };
        }
        done(null, bootstrapData());
        return null;
    case "GET /guilds":
        done(null, { guilds: guildList() });
        return null;
    case "GET /channels":
        var gid = intParam(q.guild);
        if (gid === null) throw new BackendError(400, "missing_param", "guild");
        done(null, { guild: gid, channels: channelList(gid) });
        return null;
    case "GET /messages":
        var cid = intParam(q.channel);
        if (cid === null) throw new BackendError(400, "missing_param", "channel");
        var after = intParam(q.after), before = intParam(q.before);
        if (!after && !before) subscribeChannel(cid);
        messages(cid, after, before, parseInt(q.limit, 10) || 50, function (err, res) {
            if (err) return done(err);
            res.channel = cid;
            done(null, res);
        });
        return null;
    case "POST /messages":
        needSignIn();
        var ch = intParam(body.channel);
        if (ch === null) throw new BackendError(400, "missing_param", "channel");
        send(ch, String(body.content || ""), body.nonce ? clip(String(body.nonce), 25) : null,
             intParam(body.reply_to), function (err, msg) {
            if (err) return done(err);
            done(null, { message: msg });
        });
        return null;
    case "POST /upload":
        needSignIn();
        var uc = intParam(body.channel);
        if (uc === null) throw new BackendError(400, "missing_param", "channel");
        sendPhoto(uc, String(body.content || ""), body.nonce ? clip(String(body.nonce), 25) : null,
                  intParam(body.reply_to), String(body.path || ""), function (err, msg) {
            if (err) return done(err);
            done(null, { message: msg });
        });
        return null;
    case "POST /voice":
        needSignIn();
        var vc = intParam(body.channel);
        if (vc === null) throw new BackendError(400, "missing_param", "channel");
        sendVoice(vc, body.nonce ? clip(String(body.nonce), 25) : null, intParam(body.reply_to),
                  String(body.path || ""), function (err, msg) {
            if (err) return done(err);
            done(null, { message: msg });
        });
        return null;
    case "POST /edit":
        needSignIn();
        var ec = intParam(body.channel), em = intParam(body.message);
        if (ec === null || em === null) throw new BackendError(400, "missing_param", ec === null ? "channel" : "message");
        editMessage(ec, em, String(body.content || ""), function (err, msg) {
            if (err) return done(err);
            done(null, { message: msg });
        });
        return null;
    case "POST /delete":
        needSignIn();
        var dc = intParam(body.channel), dm = intParam(body.message);
        if (dc === null || dm === null) throw new BackendError(400, "missing_param", dc === null ? "channel" : "message");
        deleteMessage(dc, dm, function (err) { done(err, err ? null : { ok: true }); });
        return null;
    case "POST /forward":
        needSignIn();
        var fc = intParam(body.channel), fm = intParam(body.message), ft = intParam(body.to);
        if (fc === null) throw new BackendError(400, "missing_param", "channel");
        if (fm === null) throw new BackendError(400, "missing_param", "message");
        if (ft === null) throw new BackendError(400, "missing_param", "to");
        forward(fc, fm, ft, body.nonce ? clip(String(body.nonce), 25) : null, function (err, msg) {
            done(err, err ? null : { message: msg });
        });
        return null;
    case "POST /react":
        needSignIn();
        var rc2 = intParam(body.channel), rm = intParam(body.message);
        if (rc2 === null || rm === null) throw new BackendError(400, "missing_param", rc2 === null ? "channel" : "message");
        react(rc2, rm, clip(String(body.emoji || ""), 80), body.on !== false, function (err) {
            done(err, err ? null : { ok: true });
        });
        return null;
    case "POST /status":
        needSignIn();
        setStatus(clip(String(body.status || ""), 16), function (err, st) {
            done(err, err ? null : { status: st });
        });
        return null;
    case "GET /mentions":
        needSignIn();
        mentions(intParam(q.before), parseInt(q.limit, 10) || 25, done);
        return null;
    case "GET /pins":
        needSignIn();
        var pc = intParam(q.channel);
        if (pc === null) throw new BackendError(400, "missing_param", "channel");
        pins(pc, done);
        return null;
    case "GET /emojis":
        needSignIn();
        var ec = intParam(q.channel);
        if (ec === null) throw new BackendError(400, "missing_param", "channel");
        serverEmojis(ec, done);
        return null;
    case "GET /gifs":
        needSignIn();
        gifs(q.q, done);
        return null;
    case "POST /typing":
        needSignIn();
        typing(intParam(body.channel), function (err) { done(err, err ? null : { ok: true }); });
        return null;
    case "POST /read":
        var rc = intParam(body.channel);
        if (rc === null) throw new BackendError(400, "missing_param", "channel");
        var st = markRead(rc, intParam(body.message_id));
        done(null, { channel: rc, unread: st.unread, mentions: st.mentions, has_unread: st.has_unread });
        return null;
    case "GET /events":
        var t = parseFloat(q.timeout);
        t = isNaN(t) ? 25 : Math.max(0, Math.min(30, t));
        if (q.channel && isSnowflake(q.channel)) subscribeChannel(q.channel);
        return hub.wait(parseInt(q.since, 10) || 0, q.epoch || null, q.channel || null, t * 1000,
                        function (res) { done(null, res); });
    case "GET /login":
        done(null, loginStatus());
        return null;
    case "POST /login/qr":
        if (token) throw new BackendError(409, "already_signed_in");
        qrStart();
        done(null, loginStatus());
        return null;
    case "POST /login/token":
        var tk = String(body.token || "").replace(/^\s+/, "").replace(/\s+$/, "");
        if (!looksLikeToken(tk)) throw new BackendError(400, "bad_token", "That doesn't look like a Discord token.");
        qr.serial++;             // a QR ticket POST still in flight must not undo this
        qrStop();
        qrSet("done");
        signIn(tk);
        done(null, loginStatus());
        return null;
    case "POST /logout":
        if (body.confirm !== "yes") throw new BackendError(400, "confirm_required", 'send {"confirm":"yes"}');
        qr.serial++;             // and a pending QR sign-in must not sign us back in
        qrStop();
        qrSet("idle");
        signOut(true);
        done(null, loginStatus());
        return null;
    }
    throw new BackendError(404, "not_found");
}

function loginStatus() {
    return { signed_in: !!token, ready: ready, user: token && me ? displayName(me) : null, qr: qrPublic() };
}

// ==========================================================================
// Start-up
// ==========================================================================

function init(env) {
    E = env;
    var gen = ++sessionGen;
    // .pragma library state outlives DirectBackend.qml: start clean after a mode switch.
    gw.state = "idle";
    gw.sessionId = null;
    gw.seq = null;
    gw.halted = "";
    qr.open = false;
    qr.state = "idle";
    ready = false;
    everReady = false;
    me = null;
    guilds = {};
    channels = {};
    store.chans = {};
    store.lru = [];
    resetSession();
    hub.epoch = nextEpoch();
    hub.log = [];
    bucket.updated = now();
    launchId = "";
    heartbeatSessionId = "";
    superProps = "";
    E.setDiscordHeaders(browserHeaders());
    store.loadRead();
    token = E.kvGet("token") || "";
    applyIdentity();
    loadBuildNumber(function () {
        if (gen !== sessionGen) return;    // direct mode was left while this was in flight
        applyIdentity();
        if (token && !gw.halted) gwConnect();  // /bootstrap may have already connected and halted
    });
}

// Leaving direct mode (switched to relay mode in settings): drop the sessions.
function shutdown() {
    sessionGen++;
    historyFetches = [];
    qr.serial++;               // a pending QR ticket exchange belongs to the old session
    gwStop();
    qrStop();
    if (qr.state === "preparing") qrSet("idle");  // a late keygen must not start QR sign-in
}
