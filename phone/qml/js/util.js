.pragma library
// Pure helpers. Written in ES3-ish JavaScript on purpose: Qt 4.7/4.8's
// JavaScriptCore is old, so no let/const, arrows, template strings or Object.keys.

var GROUP_SECONDS = 7 * 60;
var MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

function trim(s) {
    return String(s).replace(/^\s+|\s+$/g, "");
}

function pad2(n) {
    return n < 10 ? "0" + n : "" + n;
}

function dayKey(ts) {
    var d = new Date(ts * 1000);
    return d.getFullYear() + "-" + d.getMonth() + "-" + d.getDate();
}

function dayLabel(ts) {
    var now = new Date();
    var today = dayKey(now.getTime() / 1000);
    var yesterday = dayKey(now.getTime() / 1000 - 86400);
    var k = dayKey(ts);
    if (k === today) return "Today";
    if (k === yesterday) return "Yesterday";
    var d = new Date(ts * 1000);
    return d.getDate() + " " + MONTHS[d.getMonth()] + " " + d.getFullYear();
}

function clock(ts) {
    var d = new Date(ts * 1000);
    return pad2(d.getHours()) + ":" + pad2(d.getMinutes());
}

function fullTime(ts) {
    var d = new Date(ts * 1000);
    return clock(ts) + ", " + d.getDate() + " " + MONTHS[d.getMonth()] + " " + d.getFullYear();
}

function humanSize(bytes) {
    if (!bytes) return "";
    if (bytes < 1024) return bytes + " B";
    if (bytes < 1048576) return Math.round(bytes / 1024) + " KB";
    return (Math.round(bytes / 104857.6) / 10) + " MB";
}

// "E:/Images/a.jpg" (or a Unix path) -> a file: URL for Image.source.
function fileUrl(path) {
    path = String(path).replace(/\\/g, "/").replace(/^\/+/, "");
    return "file:///" + encodeURIComponent(path).replace(/%2F/gi, "/").replace(/%3A/gi, ":");
}

function nonce() {
    return "p" + new Date().getTime() + "" + Math.floor(Math.random() * 1000000);
}

// Is `cur` a continuation of `prev` (same author, close in time)? Then the
// delegate skips avatar + name, which makes busy chats far more compact.
function grouped(prev, cur) {
    if (!prev) return false;
    if (cur.isSystem || prev.isSystem || cur.replyAuthor !== "") return false;
    if (prev.authorId !== cur.authorId) return false;
    if (dayKey(prev.ts) !== dayKey(cur.ts)) return false;
    return cur.ts - prev.ts < GROUP_SECONDS;
}

function dayBreak(prev, cur) {
    if (prev && dayKey(prev.ts) === dayKey(cur.ts)) return "";
    return dayLabel(cur.ts);
}

// Flatten the relay's message JSON into ListModel-safe roles: every role is
// always present with a stable type (never null / undefined, never nested).
function toItem(m) {
    var att = (m.attachments && m.attachments.length) ? m.attachments[0] : null;
    var emb = (m.embeds && m.embeds.length) ? m.embeds[0] : null;
    var label = "";
    if (att && !att.thumb) label = att.name + " (" + humanSize(att.size) + ")";
    if (m.attachments && m.attachments.length > 1) {
        label = (label ? label + " " : "") + "+" + (m.attachments.length - (att.thumb ? 1 : 0)) + " more";
    }
    return {
        mid: String(m.id),
        nonce: m.nonce ? String(m.nonce) : "",
        authorId: String(m.author.id),
        author: m.author.name || "?",
        authorColor: m.author.color || "",
        avatar: m.author.avatar || "",
        bot: !!m.author.bot,
        body: m.text || "",
        raw: m.raw || "",                       // your own messages: the content to edit
        bodyHtml: m.html || "",
        ts: m.ts || 0,
        edited: !!m.edited,
        mine: !!m.mine,
        hl: !!m.highlight,
        isSystem: !!m.system,
        replyAuthor: m.reply ? m.reply.author : "",
        replyText: m.reply ? m.reply.text : "",
        thumb: (att && att.thumb) ? att.thumb : "",
        thumbW: (att && att.w) ? att.w : 0,
        thumbH: (att && att.h) ? att.h : 0,
        attachLabel: label,
        embedTitle: emb && emb.title ? emb.title : "",
        embedText: emb && emb.text ? emb.text : "",
        embedColor: emb && emb.color ? emb.color : "",
        // ListModel roles must be flat: the list as JSON (for the React menu) and one
        // StyledText line for the bubble, yours in the accent colour.
        reactions: m.reactions && m.reactions.length ? JSON.stringify(m.reactions) : "",
        reactLine: reactLine(m.reactions),
        grouped: false,
        day: "",
        sendState: "",      // "", "sending", "queued", "waiting", "failed"
        sendNote: ""
    };
}

var REACT_MINE = "#949cf7";

function reactLine(rs) {
    if (!rs || !rs.length) return "";
    var parts = [];
    for (var i = 0; i < rs.length; i++) {
        var r = rs[i];
        var chip = escapeHtml(String(r.label)) + "\u00a0" + (r.n | 0);
        parts.push(r.me ? '<font color="' + REACT_MINE + '"><b>' + chip + "</b></font>" : chip);
    }
    return parts.join("\u2003");    // em space between chips
}

// Escape user text for an optimistic (not yet echoed) StyledText bubble.
function escapeHtml(s) {
    return String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/\n/g, "<br>");
}
