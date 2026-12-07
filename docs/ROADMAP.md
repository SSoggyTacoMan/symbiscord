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
- **Notification settings** per server and channel (mute, mentions only), synced with Discord.

## Later: polish and platform

- **Belle notification-shade entries** for mentions (native Symbian C++ on top of the launcher).
- **Background mode**: keep the long-poll alive with the app in the background, with a battery budget.
- **Opus in direct mode**: a small Opus encoder/decoder in the native layer, so direct mode can
  send and play real voice messages without the relay.
- **Light theme** for daylight, and a font-size setting.
- **Multiple accounts** on one relay.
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
- Whether photo and voice uploads stay on by default, given the account-flagging risk the README describes.
