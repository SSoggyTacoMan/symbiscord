# CLAUDE.md — working on Symbiscord

Symbiscord is a Discord client for a Nokia N8 (Symbian Belle, Qt 4.7, Qt Quick 1.1). Think of it as a
light Discord mobile app for 2011 hardware. It has two halves that speak one protocol:

- **Relay mode (the default).** `relay/` is a Python 3 server, signed in as the owner's own
  Discord account. It does the TLS, the gateway, rendering and image shrinking. The phone only
  speaks plain HTTP + JSON to it ([docs/PROTOCOL.md](docs/PROTOCOL.md)).
- **Direct mode.** On a firmware with TLS 1.2 (Reborn CFW), `phone/qml/js/direct.js` answers the
  *same protocol* inside the app, on top of a small C/C++ native layer. No server is needed
  ([docs/DIRECT-MODE.md](docs/DIRECT-MODE.md)).

Read [README.md](README.md) for the product view: features, ban risk, and the deviations from the
original brief. Read [docs/JOURNAL.md](docs/JOURNAL.md) for what happened when, and
[docs/ROADMAP.md](docs/ROADMAP.md) for what is next.

## Layout

| Path | What |
|---|---|
| `relay/symrelay/api.py` | aiohttp routes (the whole phone protocol), relay-key check, media/GIF/voice proxies |
| `relay/symrelay/core.py` | `Relay`: event log + long-poll hub, unread markers, outbox nonces, send limiter, the `Backend` protocol |
| `relay/symrelay/discord_bridge.py` | The real backend (discord.py-self): gateway events → relay events, sends, uploads, voice messages |
| `relay/symrelay/demo.py` | Fake backend for `--demo`: the same interface, with no Discord |
| `relay/symrelay/render.py` | Discord message → phone JSON: markdown → StyledText, mentions, emoji shortcodes, GIF/voice mapping |
| `relay/symrelay/media.py` | Image/GIF shrinking (Pillow), allowed media hosts, ffmpeg voice conversion |
| `relay/symrelay/account.py`, `remote_auth.py` | Sign-in: QR (Discord remote auth), token from the phone, `--set-token`; token file handling |
| `relay/symrelay/store.py`, `hub.py`, `ratelimit.py`, `highlight.py`, `config.py` | SQLite cache, event hub, limits, mention detection, env config |
| `phone/main.cpp` | Launcher. Registers the C++ types (module `Symbiscord 1.0`) and the `native` context property |
| `phone/native/` | Direct mode's native code: `directsocket` (TLS WebSocket + zlib-stream), `racrypto` (QR sign-in RSA via vendored mbedtls), `wire.c` (JSON key dropping), `imageprovider`, `photos`, `pairserver` (sign in from a computer), `voicerecorder` |
| `phone/pinning.h` | Trust-on-first-use certificate pinning for the relay (relay mode only) |
| `phone/qml/Client.qml` | All phone networking and state: bootstrap, long-poll, reconnect, outbox, models, voice/GIF state |
| `phone/qml/DirectBackend.qml` + `js/direct.js` | Direct mode: the relay protocol in process |
| `phone/qml/*Page.qml` | Screens: Setup, Login, Home (DMs/Servers/Mentions/You), Channels, Chat, Pins, PhotoPicker, GifPicker |
| `phone/qml/MessageDelegate.qml` | One chat row. Performance-critical: read its header comment before touching it |
| `phone/qml/js/util.js`, `state.js`, `pending.js`, `emoji.js`, `theme.js`, `config.js` | Pure helpers, persisted state, outbox, emoji table (generated), theme, build-time defaults |
| `phone/tests/direct.test.js` | Node tests for direct mode against a fake Discord, plus parity with the relay's `render.py` |
| `phone/native/tests/` | Host-side C tests for `wire.c` (fuzzed against Python's json) and the WebSocket framing |
| `phone/3rdparty/` | Vendored mbedtls and qrcodegen. **Never edit, never review** (Sonar and CodeRabbit skip it) |
| `pys60/symbiscord_pipe.py` | PyS60 pipe test: phone → relay → Discord with no SDK |
| `.github/workflows/deploy-relay.yml`, `relay/deploy/` | Relay auto-deploy on pushes to `main` touching `relay/`: tests, then a forced-command SSH deploy with rollback |
| `.github/workflows/build-sis.yml` | CI that builds the `.sis` on a Windows runner: on pushes to `main` touching `phone/` (then a GitHub release `build-<n>`), or by hand for any branch |

## Commands

```bash
# Relay: set up once, then test (run from relay/)
cd relay && uv venv && uv pip install -e '.[test]'
relay/.venv/bin/python -m pytest -q relay          # from the repo root

# Relay without Discord (any UI work)
relay/.venv/bin/python -m symrelay --demo

# Phone JS: direct mode + render parity (the parity tests need relay/.venv)
node --test phone/tests/

# Native C helpers on the host
cc -O1 -o /tmp/slim phone/native/tests/slim_main.c phone/native/wire.c && python3 phone/native/tests/slim_test.py /tmp/slim
cc -O1 -o /tmp/ws phone/native/tests/ws_main.c phone/native/wire.c && /tmp/ws
```

In a fresh worktree, `relay/.venv` does not exist: create it as shown before running the Node
parity tests, or they fail on the missing Python.

**The `.sis` cannot be built on macOS.** C++ and QML are only compile-checked by the
*Build .sis* workflow. It runs by itself on pushes to `main` that touch `phone/` and publishes a release;
for any other branch run it by hand (Actions → Build .sis → Run workflow, or `gh workflow run build-sis.yml --ref <branch>`).
Nothing under `phone/` has run on a real N8 yet; the owner tests on hardware. After changing
C++ or QML, say plainly that it is unverified, and suggest the CI build.

## Rules that are easy to break

### Protocol parity (the most important invariant)
- Relay mode and direct mode must answer **the same protocol with the same JSON**. Any change to
  `relay/symrelay/render.py` or a route in `api.py` needs the matching change in
  `phone/qml/js/direct.js`, a parity test in `phone/tests/direct.test.js`, and a line in
  `docs/PROTOCOL.md`. Feature rows in `docs/DIRECT-MODE.md` say where the modes differ on purpose
  (today: direct mode cannot encode or decode Opus voice).
- Python and JS must agree on edge cases. Base64 is decoded strictly on both sides
  (`b64decode(validate=True)`), and rounding is spelled out (`int(x + 0.5)`, not `round()`).
- `direct.js` is one big file with shared helpers (`B64`, etc.). Check for name collisions before
  adding a top-level function, because a redefinition silently replaces the earlier one.

### Qt 4.7 / QML 1.1 on a 680 MHz ARM11
- QtQuick 1.1, `com.nokia.symbian 1.1`, QtMobility (`QtMultimediaKit`, feedback). No QtQuick 2,
  no `Qt.binding`, no `Array.prototype.find`-era assumptions beyond Qt 4's JavaScriptCore.
- `qreal` is a 32-bit float on Symbian ARM. Keep Discord IDs and millisecond timestamps as strings
  or JS numbers in JS, **never in QML `real` properties**.
- Remote strings go into `Text { textFormat: Text.PlainText }`. Only relay-rendered `bodyHtml` and
  `reactLine` use `Text.StyledText`, and they are escaped where they are built. Never let rich
  text auto-detect on remote input.
- Message rows: shallow trees, async images with fixed `sourceSize`, `smooth: false`, no clip. No
  per-row timers. A `Loader` only where it is empty for almost every row (the one playing GIF).
- `AnimatedImage` cannot load from an image provider. Direct mode therefore loads GIFs from their
  raw allowed URL, and the relay serves shrunk GIFs at `/gif`.
- The media player runs in another process and cannot read the app's private folder. Voice files
  live in `C:/Data/Symbiscord/voice` (`Native::voiceFolder()`), and only `rec-*` files there may be uploaded.

### Security and the account
- **Never put a Discord token, the relay key (`RELAY_KEY`) or `relay/.env` in chat, logs, tests or git.** `*.token*` is gitignored.
- Relay mode: the token lives only on the relay (owner-only file). The phone never stores it, even
  when the token is typed on the phone (`POST /login/token` passes it straight to the relay).
- Direct mode: the token is stored on the phone. The owner accepted this; keep the README's risk text accurate.
- The relay key is never baked into the `.sis` (`js/config.js` holds only the relay address), because the `.sis` is public.
- Media, GIF and voice proxies only fetch from allow-listed hosts (`allowed_media_url`,
  `allowed_gif_url`, `allowed_url` in `media.py`; `imageprovider.cpp` on the phone). Add a host there
  deliberately, never with a wildcard.
- `pairserver.cpp` serves a single random-code path on the LAN. Keep its limits: 5 wrong paths stop
  the server, it lives 10 minutes, at most 4 clients, 16 KB requests.
- This is a self-bot, and the owner accepted the ban risk. Don't add automation: the phone only does
  what the user taps, sends are rate-limited, and `@everyone`/role pings from the phone are blocked.
  Keep the README's ban-risk section accurate when features change, especially uploads.

### Deployment (relay)
- The production relay runs on a **shared** server, as the systemd unit `symbiscord`, behind nginx
  on ports 9443 (TLS) and 9080. Other people's services run there too: never touch configs that
  aren't Symbiscord's, and always run `nginx -t` before reloading nginx.
- Deploys are automatic: a push to `main` that touches `relay/` runs *Deploy relay*
  (`.github/workflows/deploy-relay.yml`): tests, then `deploy <sha>` over SSH. The deploy key is
  tied to `~/symbiscord/deploy.sh` (forced command), which copies `relay/`, keeps `.env`/db/token/venv,
  reinstalls dependencies if `pyproject.toml` changed, restarts `symbiscord` and rolls back if
  `/health` fails. See [relay/deploy/README.md](relay/deploy/README.md). So **merging relay changes
  to `main` deploys them**.
- `deploy.sh` on the server is not updated by deploys: after changing it, the owner copies it by hand.
  Never widen what the deploy key may run.
- Voice messages need `ffmpeg` on the server. Without it, `/voice` answers `501 no_ffmpeg` and everything else works.
- Deploy by hand (rsync, restart) only when the owner asks.

## Conventions

- Commit subjects: `Area: what changed`, written in plain words (`Relay: …`, `Phone: …`, `Direct mode: …`,
  `Docs: …`, `CI: …`). Group a commit by feature or area, with its tests and docs in the same commit.
- Commit and push only when the owner asks. A manual CI `.sis` build of a branch costs a Windows runner: suggest it, don't run it unasked.
  Merging to `main` builds and releases on its own, so a merge publishes a public `.sis` and
  deploys relay changes to the production relay.
- Comments explain *why* in short, plain sentences (see `MessageDelegate.qml`, `pairserver.h`).
  User-facing strings are short and concrete, with no jargon.
- When a feature lands, update in the same change: `README.md` (features, risk, status table),
  `docs/PROTOCOL.md`, `docs/DIRECT-MODE.md` (parity rows), `relay/README.md` or `phone/README.md`
  (setup, hardware checklist), and the test counts in the README status table.
- Add a dated entry to [docs/JOURNAL.md](docs/JOURNAL.md) for each meaningful batch of work, and
  move items on [docs/ROADMAP.md](docs/ROADMAP.md).
- The owner is learning. Leave clear, small decision points (with defaults that work) where a
  choice is theirs, and name them in the summary. Current ones: `SetupPage.chooseMode(found)`,
  `ChatPage.rankPeople(people, query, max)`, `ChatPage.rankChannels(channels, query, max)`
  `ChatPage.replyJumpPages`, the swipe distances `ChatPage.swipeReplyAt` / `swipeEditAt` / `swipeBackAt`,
  and `mute.js pingAllowed(channelMuted, guildMuted, isDm)`.
