# Direct mode: the N8 talks to Discord itself

Status: **built, not yet run on an N8.** The `.sis` builds in CI; the core is tested on the
Mac (`node --test phone/tests/`, 44 tests, including byte-for-byte render parity with the
relay). Phase 0 (a TLS probe) was skipped at the owner's call: Reborn's TLS 1.2 patch for
Qt apps is known to work on their phone.

**Relay mode stays**, unchanged and the default. Direct mode is a second mode with every
feature relay mode has, chosen in Connection settings → Connect through: Relay / Direct.

## Why this is possible

The relay exists because stock Belle can only do TLS 1.0, and Discord refuses TLS 1.0.
Reborn CFW adds a TLS 1.2 patch for Qt apps and current CA roots, so the app's Qt 4.7.4
`QSslSocket` and `XMLHttpRequest` can reach `discord.com`, `gateway.discord.gg` and the
CDN. **Direct mode needs a firmware like that**; on stock Belle use relay mode.

## Design: the relay, inside the app

The QML app is a thin client of the relay protocol ([PROTOCOL.md](PROTOCOL.md)). Direct
mode answers **the same protocol in process**:

```
relay mode:   QML ──HTTP/JSON──> symrelay (VPS) ──TLS 1.2──> Discord
direct mode:  QML ──same calls, same JSON──> js/direct.js (in the app) ──TLS 1.2──> Discord
```

- `Client.request(method, path, body, cb)` goes to `DirectBackend.qml` → `js/direct.js`
  instead of `XMLHttpRequest` in direct mode. Same paths, same JSON, callbacks always
  asynchronous. `/events` long-polling works the same, against an in-process event log.
- `js/direct.js` is a port of the relay: `core.py` (unread, read markers, the
  synced/floor/gap history rule, nonces, `@Name` pings), `hub.py`, `ratelimit.py`,
  `highlight.py`, `render.py` and `discord_bridge.py`, plus the gateway session
  discord.py-self runs for the relay (identify as the web client, heartbeat, resume,
  reconnect, op 7/9, op 37 guild subscriptions, close codes) and Discord's permission
  calculation. ES3-style JavaScript for Qt 4.7's engine; the environment (timers, HTTP,
  sockets, storage, crypto) is injected, so the Node tests drive it with fakes.
- C++ (`phone/native/`) does what QML can't: a WebSocket client with `zlib-stream`
  (`DirectSocket`; it drops presences, member lists and other bulk from frames over
  64 KB before JavaScript parses them), browser headers on discord.com requests,
  RSA-2048 + OAEP-SHA256 for QR sign-in (bundled mbedTLS subset, key made on a worker
  thread), and an `image://symbiscord/` provider for avatars, icons, thumbnails, letter
  avatars and the QR code.
- Images: the core emits the relay's `/media?…` and `/avatar?…` paths, and
  `Client.mediaUrl` maps them to the image provider. The screens, delegates, theme,
  outbox, drafts and gestures don't change, so both modes look and behave the same.
- Emoji become `:shortcodes:` from `js/emoji.js`, generated from the same Python `emoji`
  package the relay uses (`phone/tools/gen_emoji.py`).

## Feature parity: every relay feature, and how direct mode does it

| Feature (relay mode today) | Direct mode |
|---|---|
| Sign in by QR code, scanned with the Discord app | Same flow, on the phone: remote-auth WebSocket, RSA-OAEP-SHA256 key and decryption via bundled **mbedTLS crypto** (the SDK's OpenSSL is 0.9.8g and can't), QR drawn by a bundled QR encoder, ticket → token exchange |
| Fallback when there's no second phone or a captcha (`--set-token`) | Options → Sign in with a token, on the sign-in page (hidden input) |
| DMs, group DMs, every server ("Direct Messages" pseudo-server `"0"`) | Built from READY: private channels sorted by recency, guilds, channels |
| Only channels you can see | Port of Discord's permission-overwrite calculation (`@everyone`, roles, member overwrites, VIEW_CHANNEL / READ_MESSAGE_HISTORY) |
| Servers → channels → chat, categories, positions, topics, `#`/`@` prefixes | Same JSON from the in-app backend; UI unchanged |
| Read state syncs both ways | `MESSAGE_ACK` gateway events move the marker; reading on the N8 acks on Discord. Markers kept in the app's SQLite (LocalStorage) |
| Unread dots, mention counts per server/channel, "first sight counts as read" | Port of `core.py` unread logic + READY `read_state` + `last_message_id` |
| Mention highlight, tone + vibration + banner when not in that channel | Port of `highlight.py` (same open TODO), emits `unread` with `ping` |
| Live messages, edits, deletes | Gateway `MESSAGE_CREATE/UPDATE/DELETE` → `msg/edit/del` events |
| Typing indicator in the header | `TYPING_START` → `typing` (name from the event's member data) |
| History, "load older", catch-up after a gap | REST `GET /channels/{id}/messages` (before/after/limit), same `gap` rule |
| Optimistic send, outbox, offline queue | Unchanged (it lives in QML) |
| Nonces: retries never double-post | Discord echoes the nonce; the backend also keeps a 10-minute nonce → message map like the relay |
| Rate limit with inline hint and auto-retry | Local token bucket (burst 4, 1 per 1.5 s) **plus** Discord's own `429 retry_after` |
| `@Name` → real ping; never `@everyone`/`@here`/roles | Same resolution from recent authors; `allowed_mentions` set on every send |
| Replies (send and show), edited flag, system messages, embeds | Mapped from the message payload exactly like `discord_bridge.py` |
| Markdown, mentions, emoji → Belle-safe StyledText | Port of `render.py` to JS (runs per message) |
| Role colours on names | Guild roles from READY + `member.roles` on each message |
| Avatars, server icons, round, exact display size | Image provider: CDN `?size=64`, scaled, round with the chat background baked in, JPEG disk cache (600 files) |
| Letter avatars for people without one | Drawn by the same image provider |
| Image thumbnails shrunk to size | `proxy_url` fetched by the provider, decoded at reduced size, scaled exactly |
| Reconnecting/offline pill, never a dialog | Gateway state (connecting / resuming / ready) → `status` events |
| Session ended (password change, "log out all devices", ban) → token deleted, sign in again | HTTP 401 or gateway close 4004 → delete the stored token → sign-in page |
| Sign out from the app | Deletes the stored token, clears caches and read markers, **and signs the token out at Discord** (it was on the phone) |
| Skeletons, empty states, "N new messages", drafts, swipe to reply/edit/back, long-press menu | UI only: unchanged |
| Demo mode (fake Discord) | Stays relay-only; direct mode is tested with `phone/tests` instead |
| Status (Online / Idle / DND / Invisible) | `PATCH /users/@me/settings-proto/1` with a hand-built `PreloadedUserSettings` protobuf, plus gateway op 3; read back from READY's `user_settings_proto` and `USER_SETTINGS_PROTO_UPDATE` |
| Mentions inbox | `GET /users/@me/mentions` (Discord keeps a week) |
| Pinned messages | `GET /channels/{id}/messages/pins` |
| Forward a message | `POST /channels/{to}/messages` with `message_reference.type = 1`, like `Message.forward()`; received forwards render from `message_snapshots[0]` like the relay |
| React with a server's own emoji | `GET /guilds/{id}/emojis` when the picker opens (the gateway's emoji lists are dropped in `wire.c` to save memory); same list as the relay (`emojiChoices`, parity-tested) |
| Send a photo | `native.uploadPhoto`: shrinks and re-encodes the picture on a worker thread (no EXIF), then a multipart create-message (`payload_json` + `files[0]`) through the app's network manager. Only Discord's create-message URL or the relay's `/upload` are accepted |
| One-tap reaction bar | Same as relay mode: bundled pictures, otherwise the image provider fetches the same Twemoji release (`imageprovider.cpp` allows exactly that path on `cdn.jsdelivr.net`, like `TWEMOJI_RE` in `media.py`) or the server emoji from Discord's CDN |
| Edit, delete, remove a reaction | PATCH / DELETE through `native.httpCustom` (Qt 4.7's XMLHttpRequest refuses those verbs) |

| Sign in with a token, or from a computer | Same as relay mode: the token field and the phone's pairing page (`native/pairserver.cpp`) both call `/login/token`, which here stores the token on the phone |
| GIFs: play in chat, GIF picker | Same mapping as the relay (`gifUrl`, `messageGif`, parity-tested); the small GIF is loaded straight from Tenor/Giphy/Discord by `AnimatedImage`. Picker: `GET /gifs/search`, `/gifs/trending-gifs` |
| Voice messages | **Partly.** No Opus on the phone: recordings go out as an audio file (`voice-message.m4a`), not a voice message, and Discord's Opus voice messages can't play here (plain audio files can). Relay mode does both properly |

Not in either mode: files other than photos and recordings, threads/forums, voice calls.

## What it took

| Piece | Lines |
|---|---|
| `phone/qml/js/direct.js`: the in-app relay (gateway, state, permissions, REST, unread, render, QR sign-in, the protocol routes) | ~2100 JS |
| `phone/qml/DirectBackend.qml`: timers, XHR, storage, sockets, `native` wired into it | ~150 QML |
| `phone/native/`: WebSocket + zlib-stream, JSON slimming, headers, RSA/OAEP, image provider | ~1250 C/C++ |
| `phone/tests/direct.test.js`: fake env, gateway, Discord; render parity with `render.py` | ~780 JS |
| Bundled: mbedTLS 3.6 crypto subset (Apache-2.0), qrcodegen (MIT); see `phone/3rdparty/README.md` | |

## Decisions

**D1. Your token lives on the phone, in direct mode only.** Accepted by the owner ("just
build it"). The phone has to send it to Discord. It is stored in the app's private settings
database, which **CFWs with InstallServer/Open4All patches (Reborn included) let other apps
and USB file managers read**. Anyone with the token *is* you on Discord. Sign out in the app
deletes it and signs it out at Discord; if the phone is lost, change your Discord password.
Relay mode keeps the old rule (token never on the phone).

**D2. TLS 1.2 comes from Reborn's Qt patch.** Direct mode needs Reborn (or a firmware with
the same patch). TLS inside the app with mbedTLS stays possible later if needed.

**D3.** Sign-in is QR on the phone with no relay needed, typed token as fallback.
**D4.** Relay mode stays.

## Risks

- **Ban risk may go up; by how much is unknown.** The relay's discord.py-self mimics a desktop
  client. A phone with an unusual TLS fingerprint is easier to spot. Direct mode copies
  discord.py-self's identify properties and browser headers.
- **Memory.** The app heap is capped at 64 MB (`EPOCHEAPSIZE`). READY is slimmed in C++
  before JavaScript sees it, but a very big account may still not fit. Untested on the N8.
- **Battery and data.** Gateway heartbeat about every 41 s, plus events for all your servers
  (the relay filters these; the phone gets everything).
- **Build number.** Looked up from discord.com once a day; if that fails, a fallback number
  is used, which may be old.

## On the N8: what to try first

1. Connection settings → Direct → Use direct mode. The sign-in page shows "Making a sign-in
   key" (up to a minute the first time), then a QR code. Scan it with the Discord app.
2. Servers and DMs appear; open a channel, send, reply, read on another device.
3. Airplane mode on and off: the pill shows "Discord reconnecting…" and the chat catches up.
4. If the QR route fails (captcha), Options → Sign in with a token.
5. Things to watch: memory on a big account, image loading, battery over a day.
