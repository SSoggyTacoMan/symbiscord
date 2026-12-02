# symrelay: the Discord relay

Runs on any always-on machine on your home network (laptop, Raspberry Pi, NAS). It holds the
Discord connection (TLS 1.3 + WebSocket gateway, which the phone can't do) as an official **bot**,
caches messages in SQLite and serves plain HTTP + JSON to the phone. Protocol: [`../docs/PROTOCOL.md`](../docs/PROTOCOL.md).

## 1. Try it without Discord (demo mode)

```bash
cd relay
uv venv && uv pip install -e .        # or: python3 -m venv .venv && .venv/bin/pip install -e .
.venv/bin/python -m symrelay --demo
```

You get two fake servers with chatty fake users who type, @mention you and react to what you send.
Send `/fail` to see the failed-send state. The startup log prints the address for the phone.

## 2. Create the bot (one time, ~5 minutes)

1. Go to <https://discord.com/developers/applications> → **New Application** → name it.
2. **Bot** tab → **Reset Token** → copy it into `.env` as `DISCORD_TOKEN`. Treat it like a password.
3. Same tab, **Privileged Gateway Intents** → enable **Message Content Intent** → Save.
   (Without it, messages arrive with empty text. Presence and Server Members intents are not needed.)
4. Optional but recommended: turn **Public Bot** off so only you can invite it.
5. Invite it to your servers. Replace `APP_ID` with the Application ID from **General Information**:

   ```
   https://discord.com/oauth2/authorize?client_id=APP_ID&scope=bot&permissions=68608
   ```

   `68608` = View Channels + Send Messages + Read Message History. That is all it needs.
   (You can only add bots to servers where you have *Manage Server*. On other servers, ask an admin.)

## 3. Configure and run

```bash
cp .env.example .env
# fill in DISCORD_TOKEN, RELAY_KEY (python3 -c "import secrets; print(secrets.token_urlsafe(12))"),
# and HIGHLIGHT_USER_IDS = your personal account ID so pings to *you* light up the phone
.venv/bin/python -m symrelay
```

The relay prints the address and port to enter on the phone. Run the tests with
`uv pip install -e '.[test]' && .venv/bin/python -m pytest`.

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

- Keep it on your LAN. It speaks plain HTTP because the phone can't do modern TLS. Don't port-forward it to the internet. If you want it reachable away from home, put it behind a VPN instead.
- Set `RELAY_KEY`. Anyone on the WLAN who knows the address could otherwise read and send as your bot.
- `/media` only proxies Discord CDN hosts, so it can't be abused as an open proxy into your network.
- Phone sends can never ping `@everyone`/`@here`/roles.

## Files

| File | Role |
|---|---|
| `symrelay/core.py` | The brain: cache, unread markers, send limiter + nonce de-dup |
| `symrelay/hub.py` | Numbered event log the phone long-polls |
| `symrelay/api.py` | HTTP routes, auth, error mapping |
| `symrelay/discord_bridge.py` | discord.py client → relay |
| `symrelay/demo.py` | Fake Discord for UI work |
| `symrelay/render.py` | Markdown → Qt StyledText subset, mentions, emoji → shortcodes |
| `symrelay/media.py` | CDN fetch → small JPEG, round avatars pre-baked |
| `symrelay/highlight.py` | **Your** mention rules (see the TODO) |
