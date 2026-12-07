# Journal

What got built, when, and what was learned on the way. Newest first. Add an entry for each
meaningful batch of work; keep it short and say what is still unverified.


## 2026-12-07 — Behave like Symbian's own Messaging

- **Tap the pop-up, land in the chat.** The background pop-up now passes a command id and an
  observer (`PopupObserver` in `native.cpp`). A tap emits `native.notificationTapped(channel)`;
  `main.qml openFromPopup` brings the app forward (`TApaTask::BringToForeground`) and opens
  that conversation over Home, like a tap in Mentions. Not while signing in or setting up.
- **Back on Home hides instead of quitting** (`Native::sendToBackground`), like Messaging: the
  long-poll keeps running, so pings keep popping up. Options → Exit still quits. Decision point:
  `main.qml backAtHome()` (default `"hide"`). New libs: `apgrfx`, `ws32`.
- No protocol change, so relay and direct mode behave the same. Two QML behavior tests
  (`phone/tests/qml-behavior.test.js`): where a tapped pop-up lands (and that an unknown channel
  leaves the pages alone), and Back hiding or quitting. They check the QML logic only; the native
  side (`PopupObserver`, `TApaTask`) has no test.
- Only command ids Symbiscord handed out count as a tap, so Avkon's own close command can't
  bring the app forward.
- **Unverified:** the CI build compiled it; on hardware, whether the global pop-up really
  calls the observer, and the battery cost of staying connected.

## 2026-12-07 — Mute, and pings that behave more like Messaging

- **Mute** a DM, channel or whole server from the phone: long-press its row, or Options → Mute
  in the chat or server. Muted means no tone, buzz or pop-up, no unread dot, and a dimmed name;
  mentions still count. Kept in the phone's settings only (`js/mute.js`, 7 Node tests), cleared on
  sign-out. No protocol change, so relay and direct mode behave the same. Discord sync is next on
  the roadmap. Decision point left: `mute.js pingAllowed`.
- **Tone follows the phone profile** (`Profile.qml`, QtMobility systeminfo): none on Silent, still
  a buzz. Behind a `Loader`, so a missing module just means the tone always plays.
- **Background pop-up**: with the app in the background, a mention shows as a Belle discreet popup
  over the home screen (`Native::systemNotify`, `CAknDiscreetPopup::ShowGlobalPopupL`). In the
  foreground it's still the in-app banner.
- **Unverified:** all of it on hardware, and the Avkon call only compiles in CI. Whether tapping the
  pop-up brings the app forward is the least certain part. A server row's unread dot still counts
  its muted channels.

## 2026-12-07 — Wear OS-style home and one-tap reactions

- The DMs tab became **Chats**: every DM plus the server channels that pinged you or that you opened
  in the last week (at most 6). Kept to four tabs on purpose: the N8's screen is small.
  The order is a phone-side guess: Discord's DM order, moved by messages that arrive while the app
  runs (`Client.rankChats`, a decision point). Server channels have no "last message" time in the
  protocol, so they rank by when you opened them.
- **Reaction bar** at the top of the long-press menu: five emoji, your most used first
  (`ChatPage.rankEmoji`, a decision point), counted per account in settings.
- The phone has no emoji font, so 123 Twemoji pictures (jdecked/twemoji 17.0.3, CC-BY 4.0) are
  bundled at 32 px on black, 64 colours, 100 KB in all (`phone/tools/gen_emoji_pics.py`). Other emoji
  come from the same release through `/media`; the relay and `imageprovider.cpp` allow exactly that
  path, nothing else on jsDelivr. Server emoji use Discord's CDN, animated ones as a still.
- **Unverified on the N8:** a custom item inside Belle's `ContextMenu`, and the Chats list's live moves.

## 2026-12-07 — Plan: several people on one relay

- [MULTI-USER.md](MULTI-USER.md): invites, a session secret per phone, the Discord token
  encrypted with a key only the phone holds, a folder per user, idle accounts forgotten. A plan,
  **not built**: no code, protocol or test changed. The README now recommends self-hosting.
- **Unverified:** all of it. Open questions for the owner are at the end of the plan.

## 2026-12-07 — Relay media hardening

- First security pass over the relay. Already in place: a required 16+ character key compared in
  constant time, state changes only with the header key, media proxies limited to fixed hosts with
  no redirects and an 8 MB cap, no request log, 64 KB bodies, send limits.
- ffmpeg now reads only real audio containers from the temp file (`-format_whitelist`,
  `-protocol_whitelist file`). A crafted "audio" attachment (an HLS playlist or concat list) could
  otherwise make older ffmpeg builds open other files or URLs. Recent ffmpeg already refuses both,
  so a test checks the flags are always passed.
- Thumbnails refuse pictures over 30 megapixels before decoding (an 8 MB file can claim far more).
- **Open:** does nginx log `?key=` (used for images)? The server was unreachable from the Mac at
  the time (SSH and 9443 timed out, 443 answered), so it's unchecked.

## 2026-12-07 — Automatic relay deploys

- New workflow *Deploy relay*: on pushes to `main` touching `relay/` (or by hand) it runs the relay
  tests, then logs in with a deploy key and asks for `deploy <sha>`.
- The key is tied to `~/symbiscord/deploy.sh` by a forced command with `restrict`, so it can't run
  anything else. The script refuses commits not on `main`, keeps runtime files, reinstalls
  dependencies only when `pyproject.toml` changed, and rolls back if `/health` doesn't answer.
- Tested on the Mac with stubbed `flock`/`sudo`/`curl`: refusals, a real deploy from GitHub, and
  the rollback. **Unverified:** the first run on the server; needs the one-time setup in
  `relay/deploy/README.md` (deploy key, GitHub environment `relay` with three secrets).
- Build 23 (PR #4, forward + server emoji) released; the relay was not redeployed for it yet.

## 2026-12-06 — Forward

- Long-press → **Forward…** → a list of recent DMs, then this server's channels (not the message's
  own channel). It is Discord's own forward (`message_reference.type = 1`), so it shows as
  forwarded everywhere. `POST /forward` in both modes, with a nonce and the send limit.
- Received forwards were empty before: the content lives in `message_snapshots`. Both modes now
  show the original's text, pictures and embeds under a dim *Forwarded* line (parity-tested label).
- `Client.forwardTargets` is a decision point: which places are offered, in what order, how many.
- Review fixes: the relay passes the phone's nonce to Discord (`Message.forward()` by hand), a
  repeated nonce answers before the source channel is re-checked, a forward with no answer says
  "check the chat" instead of "not forwarded", late emoji answers after a sign-out are dropped,
  and forwarding a forward in demo mode keeps one label. CodeRabbit's Biome check is off: it
  can't parse QML's `.pragma library`.
- **Unverified:** the relay's snapshot rendering uses discord.py-self 2.1's `message_snapshots`, with
  no unit test against real Discord objects; the QML has not run on an N8.

## 2026-12-06 — React with server emoji

- The React dialog gets a last row, "Server emoji…", outside DMs. It lists the server's own
  custom emoji by `:name:` (animated ones marked, they need Nitro) and reacts with `name:id`.
- New route `GET /emojis?channel=ID`. The relay reads discord.py's cache; direct mode asks
  `GET /guilds/{id}/emojis` because `wire.c` drops the gateway's emoji lists. Both share one
  sort and filter (`render.emoji_choices` / `emojiChoices`), parity-tested. The phone keeps the
  list per server for the session.
- **Unverified on hardware:** the second dialog opens from the first one's accept handler.

## 2026-12-06 — First automatic build: voice recorder fix

- The first push build on `main` (after PR #2) failed in `native/voicerecorder.cpp`: the header
  forward-declared `QAudioCaptureSource` / `QMediaRecorder` inside `QTM_BEGIN_NAMESPACE`, but the
  Qt SDK's Symbian QtMobility declares them in the global namespace, so the names clashed. Its
  `QTM_` macros still say `QtMobility`, so the code now uses plain class names and no `QTM_` macro
  (the second try, with `QTM_PREPEND_NAMESPACE`, failed in `main.cpp`). First compile of the voice code.

## 2026-12-06 — Releases from main

- `build-sis.yml` now also runs on pushes to `main` that touch `phone/` (or the build scripts),
  then a second job publishes the `.sis` as a GitHub release `build-<run number>` with generated
  notes. Manual runs of any branch still work and never release.
- Only the release job (Linux, no toolchain) gets `contents: write`; the Windows build keeps the
  read-only token. A newer push cancels an older build still running.
- **Unverified:** the release job hasn't run yet; the first merge to `main` will show it.

## 2026-12-06 — Swipe to reply, edit, go back

- The owner's design, after Discord's app: pull a message right-to-left a little to reply, much
  further (your own message) to edit; left-to-right goes back to the channel list. Only the touched
  row slides, and the gap shows a round icon: dim, then blurple with an arrow (Reply), then light
  grey with a pencil (Edit). Each zone gives a tick, Edit a stronger buzz.
- Swiping no longer hops channels; the header's `‹ ›` arrows still do.
- Built on the existing overscroll `Flickable`: the list cancels its sideways movement and only
  the touched row binds to `contentX`, so other rows don't re-evaluate per frame. The two icons are
  32 px PNGs drawn with Pillow (`qml/icons/`), since Belle has no reply or pencil icon.
- **Unverified:** QML only; the distances and the half-speed overshoot need the N8.

## 2026-12-06 — Replies that jump

- Tap the `↳ name: text` line of a reply to centre the original. If it isn't loaded, the chat
  pages back through history (40 at a time, at most `ChatPage.replyJumpPages` = 5 pages), then
  says "too far back" or "deleted". A search that fails quietly expires after 30 s, so a later
  scroll-up doesn't jump. Phone-only: `reply.id` was already in the protocol on both sides.
- The tap reuses the row's single `MouseArea` (hit-tested against the reply line), so rows stay
  as light as before.
- **Unverified:** QML only, needs the CI `.sis` build and the N8.

## 2026-12-06 — `#channel` autocomplete

- Typing `#ge` in a server channel offers that server's text channels as chips; a tap inserts
  `<#id>`, because Discord only links a channel by its raw mention (a typed `#general` stays text).
  Not offered in DMs. Phone-only: both modes already render `<#id>`, so the protocol is unchanged.
- New decision point `ChatPage.rankChannels` (default: prefix matches, then contains, sidebar order).
- **Unverified:** QML only, needs the CI `.sis` build and the N8.

## 2026-12-06 — "Discord mobile lite": sign-in, GIFs, voice, composer

Goal from the owner: install the app, it finds the relay or direct mode by itself, sign in
three ways, then servers, channels, mentions, unreads, DMs, avatars, status, voice messages
both ways, GIFs, images, good text input and some animation, all live.

- **First run picks the mode.** `SetupPage` probes discord.com and the built-in relay
  (`js/config.js`, `DEFAULT_RELAY`) in parallel and picks direct if Discord is reachable,
  else relay. The relay key is never baked into the `.sis`.
- **Three ways to sign in** (`LoginPage` tabs): QR code (as before), **token** typed on the
  phone (relay: new `POST /login/token`, checked with Discord before it is kept, never stored on
  the phone), and **from a computer** like Discord's Wear OS app: `native/pairserver.cpp` serves
  `http://<wlan-ip>:8686/<6-digit code>` with one form, and the pasted token comes back to QML.
- **GIFs.** Relay: Discord's own GIF search (`GET /gifs`), Tenor/Giphy mapping to a still plus an
  animation, `GET /gif` proxy that shrinks GIFs (≤90 frames, ~1.5 MB). Phone: `GifPickerPage`
  (trending, search with a 700 ms pause, tap to send, hold to preview); in chat a still with a
  "GIF" tag, tap to play, one at a time.
- **Voice messages, both ways.** Relay converts with ffmpeg: phone recording → OGG/Opus with
  Discord's waveform and duration, sent as a real voice message (upload URL flow, flags 8192);
  Discord voice → MP3 for the N8 (`GET /voice`). Phone: `native/voicerecorder.cpp` (AAC/AMR/WAV,
  5-minute cap), `VoicePlayer.qml`, waveform row with progress. Direct mode sends the recording
  as an audio file and can't play Opus: no Opus codec on the phone.
- **Composer.** `@name` and `:emoji:` suggestion chips; "Voice" replaces Send
  when the box is empty; a recording bar with a pulsing dot.
- **Animations.** New messages slide in, animated typing dots, badges pop on new mentions.
- Tests: relay 65 passing, Node 65 passing (GIF, voice and token parity added).
- Security review follow-up: the pairing page listens on the WLAN address only and closes
  after one token; the page warns that the token crosses the WLAN unencrypted (no WebCrypto
  on plain-http pages, so it can't be encrypted there). Voice downloads abort as soon as they
  pass 6 MB, and the public voice folder is emptied on every launch as well as on sign-out.
- **Unverified:** all new C++/QML (no Qt 4 on the Mac; needs the CI `.sis` build and the N8),
  QtMobility multimedia in the CI SDK, ffmpeg on the production relay.
- Lessons: Python's lenient `b64decode` vs a strict JS decoder disagreed on bad waveforms, so
  both sides are strict now. A second `B64` helper in `direct.js` silently replaced the first
  and broke an unrelated test. A temporary `Native()` object cleared state in its destructor,
  so `voiceFolder()` became static.

## 2026-12-04 / 05 — Mobile-app shape: home tabs, status, mentions, pins, photos

- Home screen with **DMs, Servers, Mentions, You** tabs, like Discord's app.
- **Set status** (online, idle, DND, invisible), saved to the account.
- **Mentions inbox** (past week, grouped by conversation), with paging past hidden channels.
- **Pinned messages**, one date heading per day.
- **Quick replies** (Wear OS style) and **photo sending**: shrunk and re-encoded on the phone,
  so no EXIF leaves it.
- **Reactions, edit, delete** in both modes; many race fixes (stale callbacks, history
  replies from a previous connection, reactions during history loads, drafts capped at 30).
- Review rounds from CodeRabbit and Sonar fixed in place (JSON length check, image peak memory,
  composer guard, mention pagination, DM ordering).

## 2026-12-03 — Personal account, direct mode, CI

- The owner switched from a bot to **their own account** (accepted ban risk; README section).
  Relay sign-in by **QR code** (Discord remote auth) or `--set-token` on the server; rejected
  tokens are deleted; a stale session can't sign out a new one.
- **Direct mode**: the relay protocol answered inside the app (`js/direct.js`) on a native layer
  (TLS WebSocket with zlib-stream, QR sign-in RSA through vendored mbedtls, image provider).
  Symbian rejects data relocations to `memset`, so mbedtls gets its own `platform_zeroize`.
- **CI builds the `.sis`** natively on a Windows runner from a community SDK layer checked by
  digest (Wine on Linux hung). Manual trigger only.
- Phone restyled as a native Belle app (status bar, toolbar, list rows, menus).

## 2026-12-02 — The first version

- Relay core: SQLite cache, numbered event log with one global long-poll, unread markers, send
  limiter with nonces, demo backend, media proxy that pre-bakes round avatars.
- QML client: bootstrap, long-poll, outbox, optimistic send, message delegate tuned for the
  680 MHz CPU, swipe between channels.
- PyS60 pipe test, protocol doc, README with the deviations from the brief.
- Hardening: no rich-text auto-detection on remote strings, no QML loaded from the memory card
  in release builds, relay certificate pinned on first use.
