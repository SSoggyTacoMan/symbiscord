# Roadmap

Where Symbiscord is going. Move items between sections as they land, and add a line to
[JOURNAL.md](JOURNAL.md) when they do. "Unverified" means it is written and tested off the phone
but has not run on an N8.

## Now: get it onto the phone

The code is ahead of the hardware. Nothing under `phone/` has run on an N8 yet.

1. **Run the CI `.sis` build** on the current branch and fix compile errors. QtMobility
   multimedia (voice recording and playback) is the most likely gap in the community SDK.
2. **Install ffmpeg on the relay server**, deploy the relay, and check `/health`.
3. **Hardware pass, relay mode**, using the checklist in [phone/README.md](../phone/README.md#things-that-only-hardware-can-confirm):
   first-run mode probe, all three sign-in methods, live chat, unread badges, mention tone,
   photos, GIF picker and playback, voice record → send → play, swipe to reply / edit / go back, the split-screen keyboard.
4. **Hardware pass, direct mode** on Reborn CFW: TLS 1.2 to Discord and Tenor, the zlib gateway
   over WLAN and 3G, memory with a big account, the QR sign-in RSA timing.
5. Fix what the phone finds, then note in the README status table what is **verified**.

## Next: close the remaining gaps with the official app

- **Several people on one relay**, safely: invites, a session secret per phone, tokens encrypted
  with a key only the phone holds. Plan, not built: [MULTI-USER.md](MULTI-USER.md).

- **Threads and forum channels**: read and reply (today they are hidden).
- **Files other than photos and recordings**: show any attachment with name and size; download
  to `E:\Downloads` through the relay.
- **Custom server emoji and stickers** as small images instead of `:name:` text (reacting with
  a server's emoji works since 2026-12-06, picked by name).
- **Profiles**: tap an avatar for name, status, roles and "Message" for a DM.
- **Search** within a channel (relay-side, using Discord's search endpoint, rate-limited).
- **Friend requests and new DMs** started from the phone.
- **Notification settings synced with Discord**: read your Discord mutes (so what you muted in the
  official app stays quiet here) and change them from the phone. Phone-only mute landed 2026-12-07.

## Later: polish and platform

- **Belle notification-shade entries and a status-bar icon** for unread mentions (a Symbian
  universal-indicator plug-in). The background pop-up (2026-12-07) is the first step.
- **Background battery budget**: Back now hides the app and the long-poll keeps running
  (2026-12-07). Measure the drain on the N8; if it's bad, poll slower while hidden.
- **Home-screen widget** (Belle's HS widget publishing API): latest pings on the home screen.
- **Opus in direct mode**: a small Opus encoder/decoder in the native layer, so direct mode can
  send and play real voice messages without the relay.
- **Light theme** for daylight, and a font-size setting.
- **Signed `.sis`** (open signing), so stock firmware without an InstallServer patch can install it.

## Never

- Voice and video *calls*: the N8 can't carry them, and they would add more ban risk.
- Automation of any kind (auto-replies, scheduled sends, scraping). Symbiscord only does what
  you tap. That rule keeps the self-bot risk as low as it can be.

## Open decisions for the owner

- `ChatPage.swipeReplyAt` / `swipeEditAt` / `swipeBackAt`: how far a swipe must go (defaults
  40 / 110 / 70 in `contentX`, about 80 / 220 / 140 px of finger travel). Tune on the N8.
- `ChatPage.replyJumpPages`: how many pages of 40 older messages a reply tap may load to find
  the original (default: 5, so 200 messages).
- `SetupPage.chooseMode(found)`: which mode the first launch picks when both work (default: direct).
- `ChatPage.rankPeople(people, query, max)`: how `@` suggestions are ordered (default: names that
  start with what you typed, then names that contain it; most recent speaker first within each).
- `ChatPage.rankChannels(channels, query, max)`: how `#` suggestions are ordered (default: names
  that start with what you typed, then names that contain it; sidebar order within each).
- `mute.js pingAllowed(channelMuted, guildMuted, isDm)`: whether an @you in a muted server still
  makes a sound (default: no, muted means silent; Discord's own default lets it through, but on
  the phone server pings are only ever @you, so that would make muting a server do nothing).
- `ChatPage.rankEmoji(uses, defaults, guild, max)`: which five emoji the reaction bar offers
  (default: your most used, ties by most recent, then 👍 ❤️ 😂 😮 😢).
- `Client.rankChats(rows)`: the order of the Chats tab (default: pings, then unread, then most
  recent activity, then Discord's DM order). `Client.chatOpensMax` / `chatOpenDays` (6 / 7):
  how many opened server channels stay in Chats, and for how long.
- `main.qml backAtHome()`: what Back on the home screen does (default: `"hide"`, like Messaging:
  the app keeps running and pings keep popping up; `"quit"` closes it as before).
- Whether photo and voice uploads stay on by default, given the account-flagging risk the README describes.
