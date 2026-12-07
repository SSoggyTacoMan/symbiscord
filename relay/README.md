# symrelay: the Discord relay

Runs on any always-on machine (a VPS, a Raspberry Pi, a NAS). It holds the Discord connection
(TLS 1.3 + WebSocket gateway, which the phone can't do) **signed in as your own account**, caches
messages in SQLite and serves plain HTTP + JSON to the phone. Read the ban-risk section in the
[top-level README](../README.md#ban-risk-and-terms-of-service-read-this) first. Protocol: [`../docs/PROTOCOL.md`](../docs/PROTOCOL.md).

## 1. Try it without Discord (demo mode)

```bash
cd relay
uv venv && uv pip install -e .        # or: python3 -m venv .venv && .venv/bin/pip install -e .
.venv/bin/python -m symrelay --demo
```

Voice messages need **ffmpeg** on the relay (`sudo apt install ffmpeg`, `brew install ffmpeg`):
it turns Discord's Opus voice messages into MP3 for the phone, and the phone's recordings into
real voice messages. Without it everything else works and voice says why it can't.

You get two fake servers and two DMs with chatty fake users who type, @mention you and react to what you send.
Send `/fail` to see the failed-send state. The startup log prints the address for the phone.

## 2. Sign in (one time)

Start the relay (step 3), open Symbiscord on the N8 and enter the relay address + key. The app shows
a **QR code**. On your other phone: Discord app → your avatar → **Settings** → **Scan QR Code**, scan,
and tap **Log in**. The relay receives your token straight from Discord and saves it to
`RELAY_TOKEN_FILE` (default `account.token`, owner-only permissions). The token never reaches the N8.

No second phone? The sign-in page has two more tabs: **Token** (type or paste it on the N8) and
**Computer** (the N8 shows an address like `http://192.168.1.23:8686/482913`; open it on a computer
on the same WLAN and paste the token there). Either way the token goes to the relay once, is
checked with Discord, and is stored only here; the N8 keeps no copy.

Or paste the token on the server instead (hidden prompt, nothing in your shell history), then restart the relay:

```bash
.venv/bin/python -m symrelay --set-token
sudo systemctl restart symbiscord
```

Sign out from the app (Options → Sign out of Discord) or with `--sign-out`; both delete the token file.

## 3. Configure and run

```bash
cp .env.example .env
# fill in RELAY_KEY (python3 -c "import secrets; print(secrets.token_urlsafe(24))")
.venv/bin/python -m symrelay
```

The relay prints the address and port to enter on the phone. Run the tests with
`uv pip install -e '.[test]' && .venv/bin/python -m pytest`.

### Automatic deploys

The owner's production relay updates itself when relay changes reach `main`: see
[deploy/README.md](deploy/README.md) for how, and the one-time setup.

### Keep it running (Linux / Raspberry Pi, systemd)

```ini
# /etc/systemd/system/symrelay.service
[Unit]
Description=Symbiscord relay
After=network-online.target

[Service]
WorkingDirectory=/home/pi/symbian-discord/relay
ExecStart=/home/pi/symbian-discord/relay/.venv/bin/python -m symrelay
Restart=always
User=pi

[Install]
WantedBy=multi-user.target
```

Then run `sudo systemctl enable --now symrelay`. Give the machine a fixed LAN IP (DHCP reservation in your router) so the phone's saved address keeps working.

## Security notes

- **The relay can act as you.** Its token file is your whole Discord account: keep the server's
  login locked down, and back up nothing that contains `account.token`.
- **Never expose the relay's own port.** Bind it to `127.0.0.1` and put a TLS front end before it
  (the N8 can do TLS 1.0; the app pins the relay's certificate on first use).
- Set a long `RELAY_KEY`. Anyone who knows it can read and send as you.
- `/media` only proxies Discord CDN hosts, so it can't be abused as an open proxy into your network.
- Phone sends can never ping `@everyone`/`@here`/roles.

## Files

| File | Role |
|---|---|
| `symrelay/core.py` | The brain: cache, unread markers, send limiter + nonce de-dup |
| `symrelay/hub.py` | Numbered event log the phone long-polls |
| `symrelay/api.py` | HTTP routes, auth, error mapping |
| `symrelay/discord_bridge.py` | discord.py-self client (your account, DMs, read state) → relay |
| `symrelay/account.py` | Sign-in state, token file, sign-out |
| `symrelay/remote_auth.py` | QR sign-in (Discord's remote-auth gateway) |
| `symrelay/demo.py` | Fake Discord for UI work |
| `symrelay/render.py` | Markdown → Qt StyledText subset, mentions, emoji → shortcodes |
| `symrelay/media.py` | CDN fetch → small JPEG, round avatars pre-baked |
| `symrelay/highlight.py` | **Your** mention rules (see the TODO) |
