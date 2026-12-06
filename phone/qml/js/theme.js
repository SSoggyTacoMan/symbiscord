.pragma library
// What is NOT the platform's: Discord meanings and layout numbers.
//
// Everything that should look native (text colours, list rows, headings, press
// feedback, fonts) comes from Qt Quick Components' platformStyle / ListItem /
// ListItemText / ListHeading instead, so the app follows the phone's Belle theme.
// platformStyle is a QML context property; this .pragma library can't see it.

// Surfaces. True black like Belle's own apps, which also switches the N8's AMOLED
// pixels off. The relay bakes bgChat into round avatar corners (relay/symrelay/media.py BG).
var bgChat     = "#000000";
var bgRaised   = "#161616";   // embeds, placeholders' base
var bgPressed  = "#262626";   // press feedback on custom rows (messages)
var line       = "#2a2a2a";   // hairlines between header/composer and content
var skeleton   = "#262626";

// Discord meanings, used sparingly as accents on black.
var accent     = "#5865f2";   // Discord blurple: BOT tag, "new messages" pill, embed default
var bgMention  = "#231d0c";   // a message that mentions you
var swipeIdle  = "#4e5058";   // swipe icon before letting go would do anything
var swipeEdit  = "#949ba4";   // swipe icon in the edit zone: light grey, unlike Reply's blurple
var barMention = "#f0b232";
var green      = "#23a55a";
var orange     = "#f0b232";
var red        = "#f23f43";   // mention count badge, errors
var offline    = "#80848e";   // invisible / offline status
var link       = "#00a8fc";

// nHD (360x640) sizes for the custom-drawn chat. Touch targets never below 48 px.
var fontLarge  = 22;
var fontNormal = 20;
var fontSmall  = 17;
var fontTiny   = 15;
var touch      = 56;
var pad        = 10;
var avatar     = 40;

// Your status (Client.myStatus), with Discord's colours and names.
function statusColor(s) {
    return s === "online" ? green : s === "idle" ? orange : s === "dnd" ? red : offline;
}
function statusLabel(s) {
    return s === "online" ? "Online" : s === "idle" ? "Idle" : s === "dnd" ? "Do Not Disturb" : "Invisible";
}
