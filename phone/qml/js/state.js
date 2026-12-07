// Mutable client state. Deliberately NOT `.pragma library` and imported only by
// Client.qml: QML 1 `property variant` holds *copies* of JS objects, so maps
// that must be mutated in place live here instead.

var guilds = [];          // [{id, name, icon, channels: [...]}] from /bootstrap
var channels = {};        // channelId -> {id, name, guild, category, topic}
var unread = {};          // channelId -> {unread, mentions, has_unread}
var order = {};           // guildId -> [channelId, ...] (for swipe prev/next)
var cache = {};           // channelId -> [message json, ...] newest last (recent channels only)
var cacheOrder = [];      // LRU of channel ids in `cache`
var typing = {};          // user name -> ms timestamp of last typing event
var outbox = [];          // [{nonce, channel, content, replyTo, state, sendNote}] not yet confirmed
var emojis = {};          // guildId -> [{key, label, animated}] for the react picker, this session only
var drafts = {};          // channelId -> composer text
var muted = {};           // channel, DM or server id -> 1, muted on this phone (js/mute.js)
var emojiUse = null;      // {key: {n, t, g}}: emoji you react with (js/emojibar.js noteUse), loaded on first use
var emojiUseFor = "";     // the account emojiUse belongs to
var touched = {};         // channelId -> ms: new message or opened, this session (Chats order)
var opens = null;         // {channelId: ms}: server channels you opened lately, kept per account
var opensFor = "";        // the account opens belongs to
var pollXhr = null;       // in-flight long-poll XHR (a variant property would hold a useless copy)
var lastTypingSent = 0;   // ms; never in a QML `real` (32-bit float on Symbian ARM)
