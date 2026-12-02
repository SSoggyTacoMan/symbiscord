# Symbiscord

A real Discord client for a Nokia N8 (Symbian Belle, Delight CFW), built as a passion project.

```mermaid
flowchart LR
  phone["N8: Symbiscord (Qt Quick 1.1)<br/>plain HTTP + JSON"] -- "home WLAN<br/>long-poll /events" --> relay["symrelay (Python 3)<br/>discord.py bot · SQLite cache<br/>image shrinker · rate limiter"]
  relay -- "TLS + WebSocket gateway" --> discord["Discord"]
```

The phone can't speak modern TLS, so it never talks to Discord. The relay does everything
clever, and the phone is a fast, thin, good-looking terminal.

| Folder | What |
|---|---|
| [`relay/`](relay/README.md) | The relay. Bot setup steps, config, demo mode, tests |
| [`phone/`](phone/README.md) | The QML app, launcher, `.pro` for the `.sis`, dev loop |
| [`pys60/`](pys60/symbiscord_pipe.py) | PyS60 pipe test: proves phone → relay → Discord in 2 minutes, no SDK |
| [`docs/PROTOCOL.md`](docs/PROTOCOL.md) | The phone ⇄ relay API |

## Quick start

1. **Relay, demo mode** (no Discord needed): `cd relay && uv venv && uv pip install -e . && .venv/bin/python -m symrelay --demo`
2. **Prove the pipe (M0):** copy `pys60/symbiscord_pipe.py` to the phone, run it from the Python
   shell, and enter the address the relay printed. You should see "Pipe OK!" and the demo chat.
3. **Real Discord:** follow [relay/README.md](relay/README.md) (create bot, Message Content intent, invite, `.env`).
4. **The app:** build the `.sis` once ([phone/README.md](phone/README.md)), install, enter relay address + key.
   From then on it opens straight into your last channel, already live.

## What v1 does

- Servers → channels → conversation, with Belle's own status bar, toolbar (Back / Options) and context menus.
- Live updates over one long-poll connection: new messages, edits, deletes, typing indicator in the header.
- Unread dots + mention counts per server and channel. Mentions are highlighted in the chat, and a
  tone + vibration + banner fires when you're not looking at that channel.
- Optimistic send: your message appears instantly as *Sending…*, then becomes the real one.
  Offline? It waits in an outbox and goes out on reconnect. Rate-limited? Inline hint, auto-retry.
  Rejected? Tap to retry, or Discard from the long-press menu. Retries can't double-post (nonces).
- Long-press a message: timestamp, Reply, Copy text, Mention author.
- Swipe sideways (or tap `‹ ›` in the header) to hop to the neighbouring channel. Drafts are kept per channel.
- Skeleton rows while loading, "No messages yet, say hi!", "N new messages ↓" when scrolled up,
  a small reconnecting/offline pill (never a dialog), and a clear "can't reach relay" screen with retry and change-relay buttons on launch.
- Avatars, server icons and image thumbnails, shrunk to exact display size by the relay.

Not in v1: uploads, reactions, threads/forums, DMs, voice (never), Belle notification-shade
entries (those need native Symbian C++ on top of the launcher; the tone + banner covers it for now).

## Ban risk and Terms of Service: read this

- **This uses a bot token, never your user token.** Self-bots (automating a user account) violate
  Discord's Terms of Service and get accounts banned. A bot token is official API usage.
- Third-party *clients* are still a gray zone: you're reading Discord through your own bot, and the
  people you talk to see a bot (tagged BOT) speaking, not your account.
- **Read-mostly use is low risk.** Sending text at human pace is fine. The relay enforces a send rate
  limit and blocks `@everyone`/role pings from the phone.
- A **fresh bot account that uploads media can get spam-flagged.** The Discord-WearOS author ran into
  this. Symbiscord deliberately has no upload feature.
- Only invite the bot to servers where you have permission to add bots.

## Where I deviated from the brief, and why

1. **One global long-poll (`/events?since=seq`) instead of per-channel polling.** A numbered event log
   gives unread badges for *every* channel over a single open request. Full message bodies come only
   for the channel on screen. An `epoch` tells the phone the relay restarted, so it can resync cleanly.
2. **`/bootstrap`**: servers + channels + unread state in one request, because round trips are the
   slow part on Symbian WLAN.
3. **Send nonces and idempotent POST.** After a WLAN drop the phone can't know whether a send
   landed. Retrying with the same nonce is always safe, which is what makes "no lost input" hold.
4. **The relay renders text.** Markdown → Qt `StyledText` subset, mention IDs → names, Unicode emoji →
   `:shortcodes:` (Symbian fonts have none), and `@Name` typed on the phone → a real ping. This keeps
   regex work off the 680 MHz CPU.
5. **Round avatars pre-baked into tiny JPEGs** (corners painted the chat background colour), plus generated
   letter avatars. QML 1.1 has no cheap circular clip, so the relay does it once and the phone just blits.
6. **Server list instead of an icon rail/grid.** At 360 px, a list with 48 px icons keeps names and
   counts readable and scales to many servers.
7. **Swipe = rubber-band overscroll + header arrows.** A full horizontal pager of chat lists would hold
   several message lists in memory. Overscroll gives the same gesture for one list's cost.
8. **PyS60 is a pipe test, not a prototype UI.** QML's XHR proved enough to build the real client
   directly. The PyS60 script still gives the "prove the pipe in 2 minutes" moment without the SDK.
9. **Read markers live on the relay**, because bots have no Discord read state.
10. **Demo mode** (`--demo`) for building and testing the UI without a bot, a token, or any rate limits.
11. **The launcher loads QML from the memory card when present**, so you compile once and iterate by copying files.

## Status

| Milestone | State |
|---|---|
| M0 pipe | Done: relay `/health`, PyS60 pipe test (its JSON decoder is tested against live relay output) |
| M1 read + live | Done: relay is tested end to end (23 tests + live curl checks); QML written, untested on hardware |
| M2 send | Done: rate limit with 429, nonces, failure states |
| M3 comfort | Done: unread, mention tone, avatars/media, polish |
| M4 packaging | `.pro`, `.qrc`, icon, launcher written. **`.sis` not built** (needs the Windows Qt SDK) |

**Not verified on a real N8 yet:** everything under `phone/`. See the hardware checklist in
[phone/README.md](phone/README.md#things-that-only-hardware-can-confirm).
