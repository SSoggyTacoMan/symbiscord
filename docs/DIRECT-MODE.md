# Direct mode: the N8 talks to Discord itself (plan, not built)

Status: **proposal**. Nothing here is implemented.

**Relay mode stays**, unchanged and fully supported. Direct mode is a second mode with
**every feature relay mode has**, chosen in Relay settings → Mode: Relay / Direct.

## Why this is possible now

The relay exists because stock Belle can only do TLS 1.0, and Discord refuses TLS 1.0.
Reborn CFW (N8 build v20261129) adds "TLS 1.2 support patch for Qt apps", updated CA
roots and "HTTPS services access from all native, Qt and Java apps". If that works for
our Qt 4.7.4 `QSslSocket`, the phone can reach `discord.com`, `gateway.discord.gg` and
the CDN itself. **Unverified until Phase 0 runs on your N8.**

## Design: the relay, inside the app

The QML app is a thin client of the relay protocol ([PROTOCOL.md](PROTOCOL.md)). Direct
mode implements **the same protocol in-process**, in C++:

```
relay mode:   QML ──HTTP/JSON──> symrelay (VPS) ──TLS 1.2──> Discord
direct mode:  QML ──calls/signals, same JSON──> DirectBackend (C++, in the app) ──TLS 1.2──> Discord
```

- `Client.request(method, path, body, cb)` goes to `DirectBackend.request(...)` instead of
  `XMLHttpRequest` when the mode is Direct. Same paths, same JSON in and out.
- `/events` long-polling becomes a Qt signal carrying the same event objects (`msg`,
  `edit`, `del`, `typing`, `unread`, `status`, `tree`).
- Images: relay-relative URLs (`/media?...`, `/avatar?...`) become
  `image://symbiscord/...`, served by a C++ image provider doing what `media.py` does.
- The screens, delegates, theme, outbox, drafts and gestures don't change, so both modes
  look and behave the same.

**Parity is tested, not hoped for.** A conformance suite runs the same scenarios (bootstrap,
history, send with nonce, retry, 429, edit, delete, typing, read on another device,
mention ping, sign-out) against the relay (demo mode) and against `DirectBackend` driven by
a fake Discord gateway, and compares the JSON field by field. `DirectBackend` is plain Qt 4
C++, so the suite runs on Linux CI with Qt 4.8 (e.g. `ubuntu:18.04` + `libqt4-dev`). Only
the last mile is tried on the phone.

## Feature parity: every relay feature, and how direct mode does it

| Feature (relay mode today) | Direct mode |
|---|---|
| Sign in by QR code, scanned with the Discord app | Same flow, on the phone: remote-auth WebSocket, RSA-OAEP-SHA256 key and decryption via bundled **mbedTLS crypto** (the SDK's OpenSSL is 0.9.8g and can't), QR drawn by a bundled QR encoder, ticket → token exchange |
| Fallback when there's no second phone or a captcha (`--set-token`) | Paste/type the token on a hidden-input page. A relay one-time handover stays optional |
| DMs, group DMs, every server ("Direct Messages" pseudo-server `"0"`) | Built from READY: private channels sorted by recency, guilds, channels |
| Only channels you can see | Port of Discord's permission-overwrite calculation (`@everyone`, roles, member overwrites, VIEW_CHANNEL / READ_MESSAGE_HISTORY) |
| Servers → channels → chat, categories, positions, topics, `#`/`@` prefixes | Same JSON from the in-app backend; UI unchanged |
| Read state syncs both ways | `MESSAGE_ACK` gateway events move the marker; reading on the N8 acks on Discord. Markers kept in the app's SQLite (LocalStorage) |
| Unread dots, mention counts per server/channel, "first sight counts as read" | Port of `core.py` unread logic + READY `read_state` + `last_message_id` |
| Mention highlight, tone + vibration + banner when not in that channel | Port of `highlight.py` (your mention rules), emits `unread` with `ping` |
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
| Avatars, server icons, round, exact display size | Image provider: CDN `?size=` (power of two ≥ display size), scale, round mask with `QPainter`, JPEG disk cache on E: |
| Letter avatars for people without one | Drawn by the same image provider |
| Image thumbnails shrunk to size | Media proxy URL with width/height and JPEG/PNG format (the N8 can't decode WebP) → provider scales exactly |
| Reconnecting/offline pill, never a dialog | Gateway state (connecting / resuming / ready) → `status` events |
| Session ended (password change, "log out all devices", ban) → token deleted, sign in again | HTTP 401 or gateway close 4004 → delete the stored token → sign-in page |
| Sign out from the app | Deletes the stored token, clears caches and read markers |
| Skeletons, empty states, "N new messages", drafts, swipe between channels, long-press menu | UI only: unchanged |
| Demo mode (fake Discord) | Stays relay-only; direct mode is tested with the conformance suite instead |

Not in either mode (unchanged): uploads (deliberately, they get accounts flagged),
reactions, threads/forums, voice.

## What it costs

| Piece | Rough size |
|---|---|
| WebSocket client (RFC 6455) over `QSslSocket` (Qt 4 has none) | ~350 lines C++ |
| `zlib-stream` inflate with the SDK's zlib (`stdapis/zlib.h`, `libz.dso`) | ~80 |
| Gateway session: identify as a user client, heartbeat, resume, reconnect, op 7/9 | ~300 |
| Streaming JSON for READY (Qt 4 has no JSON class; a personal account's READY can be several MB) | ~400 |
| Event handling and state (guilds, channels, DMs, roles, read state) | ~450 |
| Permission calculation | ~100 |
| REST (history, send, typing, ack, 429) with client headers | ~250 |
| Unread, mentions, highlight rules, nonce map, rate limiter | ~300 |
| Image provider (fetch, scale, round, letter avatars, disk cache) | ~250 |
| QR sign-in (remote-auth flow) + token storage + sign-out | ~350, plus bundled mbedTLS crypto subset and a QR encoder |
| `render.js` (port of `render.py`) | ~150 JS |
| Mode switch, settings, `Client.qml` routing | ~150 QML/JS |
| Conformance suite + fake gateway | ~600 |

About **3.5–4k lines** of our own code: more than the whole app today. Plus two
small bundled libraries (mbedTLS crypto subset, Apache-2.0; a QR encoder, MIT).

## Decisions still yours

**D1. Your token lives on the phone, in direct mode only.** The phone has to send it to
Discord. It would be stored in the app's private folder (`\private\E0D15C0D\`). Symbian
normally walls that off, **but CFWs with InstallServer/Open4All patches (Reborn presumably
included) let other apps and USB file managers read it.** Anyone with the token *is* you on
Discord. Losing the phone means changing your Discord password to kill it. Relay mode keeps
the old rule (token never on the phone). README's security and ban-risk sections get a
direct-mode part. **Needs your explicit yes before Phase 2.**

**D2. Where TLS 1.2 comes from.** (a) Reborn's Qt patch: almost free, direct mode then
needs Reborn. (b) mbedTLS TLS in the app: works on any firmware. Since mbedTLS crypto is
bundled for QR sign-in anyway, (b) is a smaller step than it sounds. Phase 0 decides; (a)
first.

**Decided:** relay mode stays (D4). Sign-in is QR on the phone with no relay needed (D3),
with a typed token as fallback.

## Risks

- **Ban risk may go up; by how much is unknown.** The relay's discord.py-self mimics a desktop
  client. A phone with an unusual TLS fingerprint is easier to spot. We copy
  discord.py-self's identify properties and headers exactly.
- **Memory.** The app heap is capped at 64 MB (`EPOCHEAPSIZE`). If READY doesn't fit even
  when streamed, direct mode won't work for big accounts. Phase 2 measures this first.
- **Battery and data.** Gateway heartbeat about every 41 s, plus events for all your servers
  (the relay filters these; the phone gets everything). Measured in Phase 6.
- **Testing loop.** Each phone test is a 2-minute build plus you installing it. The
  conformance suite keeps that to the last mile.

## Phases (each ends with something you can try)

0. **TLS check.** "Test direct connection" button in Relay settings:
   `GET https://discord.com/api/v9/gateway` from the app, shows success or the TLS error.
   No token. Settles D2.
1. **Transport.** WebSocket + zlib-stream + heartbeat, conformance-suite skeleton and fake
   gateway on Linux CI. On the phone: connect, receive HELLO, stay connected.
2. **Read.** Token sign-in (typed, for testing), streamed READY, permissions, servers,
   channels, DMs, history, live messages, edits, deletes, typing, unread, read sync,
   mention ping. Memory measured on your N8. *Stop point if it doesn't fit.*
3. **Write.** Send with nonce, replies, `@Name` pings, rate limit + 429, ack, typing.
4. **Looks.** Image provider (avatars, icons, thumbnails, letter avatars), `render.js`,
   role colours, embeds.
5. **Sign-in.** QR on the phone (mbedTLS crypto, QR encoder, remote-auth), sign-out, 401
   handling, mode switch in settings, docs.
6. **Parity sweep.** Every row of the table above passes the conformance suite and a manual
   run on the N8; reconnect/resume on flaky 3G; a day-long battery check.
