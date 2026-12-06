// Build-time defaults. Change DEFAULT_RELAY for your own relay before building the .sis.
// The relay KEY is never baked in: the .sis can be downloaded by anyone, and the key is
// what keeps strangers out of the account the relay is signed in as.
.pragma library

var DEFAULT_RELAY = "https://symbiscord.ssoggy.com:9443";
