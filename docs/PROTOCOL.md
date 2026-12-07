# Phone ⇄ relay protocol (v1)

Plain HTTP/1.1 + JSON on the LAN. Designed for Qt 4.7/4.8 `XMLHttpRequest` and PyS60 `httplib`.

## Conventions

- **Auth:** `X-Relay-Key: <RELAY_KEY>` header, or `?key=` in the query (QML `Image` cannot set headers). `/health` is open but only reveals details when authed. Wrong or missing key → `401 {"error":"bad_key"}`.
- **IDs are strings.** Discord snowflakes are 64-bit; JS numbers lose precision past 2^53.
- **JSON is ASCII-only** (`\uXXXX` escapes). Unicode emoji are converted to `:shortcodes:` on the relay (Symbian fonts have no emoji).
- **Errors:** `{"error": "<code>", "detail": "..."}` with a matching status.
- **Bodies:** JSON (`Content-Type: application/json`) or form-encoded (`application/x-www-form-urlencoded`, handy for PyS60).
- Large responses are gzip-compressed when the client sends `Accept-Encoding: gzip` (Qt's network stack does this automatically).

## Endpoints

| Method | Path | Purpose |
|---|---|---|
| GET | `/health` | `{ok, app:"symrelay", version, auth_required, authed, [ready, me, epoch, seq]}` |
| GET | `/bootstrap` | Everything for launch in one round trip: `{epoch, seq, ready, signed_in, me:{id,name,avatar,status}, guilds:[{id,name,icon,unread,mentions,has_unread, channels:[{id,name,kind,icon?,category,position,topic,guild,unread,mentions,has_unread}]}]}`. `signed_in:false` → show the sign-in page. Guild `"0"` holds DMs; `kind` is `text`, `dm` or `group`; DM channels carry an `icon` (the other person's avatar, or a letter avatar). `me.status` is `online`, `idle`, `dnd` or `invisible`. |
| GET | `/guilds` | `{guilds:[...]}` (same objects as above, without channels) |
| GET | `/channels?guild=ID` | `{guild, channels:[...]}` |
| GET | `/messages?channel=ID[&before=ID│&after=ID][&limit=1..100]` | `{channel, messages:[...oldest first], more_before?, gap?}`. With `after`, `gap:true` means the phone fell too far behind: replace the list with the returned latest page. |
| POST | `/messages` | `{channel, content, nonce?, reply_to?}` → `{message}`. See *Sending*. |
| POST | `/edit` | `{channel, message, content}` → `{message}`. Your own messages only (`403 not_yours`); same content rules and rate limit as sending. |
| POST | `/delete` | `{channel, message}` → `{ok}`. Your own messages only. Already gone at Discord counts as done. |
| POST | `/react` | `{channel, message, emoji, on?}` → `{ok}`. `emoji` is a reaction `key` (the emoji itself, or `name:id` for a custom one); `on:false` removes yours. The change arrives as an `edit` event. `400 bad_emoji` for anything else. |
| POST | `/upload` | `multipart/form-data` with `channel`, `content?` (the caption), `nonce?`, `reply_to?` and `file` (a JPEG or PNG, ≤ 1 MiB) → `{message}`. The relay re-encodes anything that isn't already a clean JPEG (EXIF stripped, ≤ 2560 px). Same nonce and rate-limit rules as `/messages`. `400 bad_photo` for anything that isn't such a picture, `413 too_big`. Direct mode takes JSON instead, with `path` (a picture file on the phone) in place of `file`. |
| POST | `/voice` | `multipart/form-data` with `channel`, `nonce?`, `reply_to?` and `file` (a recording: AAC/M4A, AMR or WAV, ≤ 3 MiB, ≤ 5 min) → `{message}`. The relay converts it with ffmpeg to OGG/Opus, measures its length and waveform, and sends a real Discord **voice message**. Same nonce and rate-limit rules. `400 bad_audio` (not audio, too short), `501 no_ffmpeg`. Direct mode takes JSON with `path` instead and sends the recording as an audio file (it can't encode Opus). |
| GET | `/voice?u=<discord cdn url>` | A voice message or audio attachment as MP3 (mono, 32 kbit/s), which the N8 can play. Direct mode has no transcoder: it downloads plain audio files itself and can't play Opus voice messages. |
| GET | `/gifs[?q=text]` | GIF picker: Discord's own Tenor search, trending when `q` is empty → `{query, gifs:[{url, title, preview, src, w, h}]}`. Send `url` as a normal message (Discord turns it into the GIF); `preview` is a still for the grid, `src` the animation. |
| GET | `/gif?u=<url>&s=16..240` | An animated GIF shrunk for the phone (≤ 90 frames, ~1.5 MiB). Discord, Tenor and Giphy media hosts only. Direct mode loads the (already small) GIF itself. |
| POST | `/status` | `{status}` (`online`, `idle`, `dnd`, `invisible`) → `{status}`. Saved to the account's settings, like the official clients. Everyone's phones get a `presence` event. `400 bad_status` otherwise. |
| GET | `/mentions[?before=ID][&limit=1..50]` | Recent pings (Discord keeps a week), newest first: `{messages:[...], more, next}`; ask for `before=next` to page on (`next` can point past pings the phone can't open). Each message also has `where`: `"#general · Server"`, `"@Name"` for a DM, or a group DM's name. Only channels the phone can open. |
| POST | `/forward` | `{channel, message, to, nonce?}` → `{message}`: Discord's own forward of `message` into channel `to`. Counted against the send limit; a repeated `nonce` returns the same message. `404 unknown_channel` / `unknown_message`, `403 forbidden` if you can't send there |
| GET | `/emojis?channel=ID` | `{channel, emojis:[{key, label, animated}]}`: the custom emoji of the channel's server for the react picker, sorted by name (`[]` in DMs). `key` is `name:id`, ready for `/react`. Emoji Discord has switched off are left out; at most 500 |
| GET | `/pins?channel=ID` | `{channel, messages:[...]}`: the channel's pinned messages, most recently pinned first |
| POST | `/typing` | `{channel}`: shows "you are typing" on Discord for ~10 s |
| POST | `/read` | `{channel, message_id?}`: move the read marker (default: newest) → `{unread, mentions, has_unread}` |
| GET | `/events?since=SEQ&epoch=E[&channel=ID][&timeout=0..30]` | Long-poll, see below |
| GET | `/media?u=<discord cdn url>&s=16..360[&shape=circle]` | Downscaled JPEG (q60 ≤160 px, q70 above; first frame of a GIF). Only Discord CDN hosts, Tenor/Giphy media for GIF stills, and one pinned Twemoji release's 72x72 PNGs (`https://cdn.jsdelivr.net/gh/jdecked/twemoji@17.0.3/assets/72x72/<code points>.png`, for the reaction bar's emoji the `.sis` doesn't bundle) are proxied. |
| GET | `/avatar?name=X&s=N` | Generated round letter avatar (JPEG) |
| GET | `/login` | `{signed_in, ready, user, qr:{state, serial, user?, error?, expires_in?}}`. QR states: `idle starting qr scanned done expired cancelled failed` |
| POST | `/login/qr` | Start a QR sign-in (no-op if one is running; `409` when already signed in) |
| POST | `/login/token` | `{token}`: sign in with a token typed on the phone (or sent from the phone's computer pairing page). The relay checks it with Discord first (`400 bad_token` if it isn't shaped like one, `400 token_refused` if Discord says no, `502` if Discord can't be asked), then stores it like a QR sign-in → the `/login` status. |
| GET | `/login/qr.png` | The current QR code (PNG, black on white), `404` unless state is `qr`. Add `?n=<serial>` to defeat image caching |
| POST | `/logout` | `{confirm:"yes"}`: delete the token and sign out. Everyone's phones get a `tree` event and re-bootstrap |

In relay mode the token never comes back out of this API, and the phone never stores it. It goes
in only once, on `/login/token`, when you type it on the phone instead of scanning a QR code.

### Direct mode

In direct mode the app answers this same API in process (`phone/qml/js/direct.js`, see
[DIRECT-MODE.md](DIRECT-MODE.md)); nothing goes over the network between the screens and it.
Differences:

- No relay key. `/health` adds `"direct": true`.
- `/media` and `/avatar` paths are not fetched over HTTP: `Client.mediaUrl` maps them to the
  `image://symbiscord/` provider. The QR code is `image://symbiscord/qr/<serial>`.
- QR state `preparing`: the phone is making its RSA key (up to a minute the first time).
- `POST /login/token` `{token}`: sign in with a typed token (the fallback for a captcha or no
  second phone). `400 bad_token` if it doesn't look like one.
- `POST /logout` also signs the token out at Discord, since it was stored on the phone.
- `PATCH` and `DELETE` (edit, delete, remove a reaction) go through `native.httpCustom`: Qt
  4.7's `XMLHttpRequest` only allows `GET`, `HEAD`, `POST` and `PUT`.
- Sends and history get Discord's own `429` (with `retry_after`) as well as the local limit;
  a dead token answers `409 signed_out` and the app shows the sign-in page.

### Message object

```json
{
  "id": "1577773807162911264", "channel": "…", "guild": "…",
  "author": {"id": "…", "name": "Aino", "avatar": "/media?s=40&u=…&shape=circle", "color": "#f47fff", "bot": false},
  "text": "plain text, mentions resolved (@Aino, #general, :emoji:)",
  "html": "StyledText subset: <b> <i> <u> <font color> <br>, already escaped",
  "ts": 1796240989, "edited": false, "mine": false, "highlight": false, "system": false,
  "nonce": null,
  "reply": {"id": "…", "author": "Ville", "text": "snippet"} | null,
  "attachments": [{"name": "img.jpg", "size": 12345, "image": true, "w": 800, "h": 600, "thumb": "/media?s=240&u=…"}],
  "embeds": [{"title": "…", "text": "…", "color": "#5865f2"}],
  "reactions": [{"key": "👍", "label": ":thumbs_up:", "n": 3, "me": true}],
  "gif": {"src": "/gif?s=200&u=…", "thumb": "/media?s=240&u=…", "w": 498, "h": 280} | null,
  "voice": {"src": "/voice?u=…", "secs": 7, "wave": "1359753124…", "opus": true} | null,
  "raw": ":thumbs_up: content as sent, for the edit box (your own messages only)"
}
```

`gif` is the message's first GIF (a `.gif` attachment, or a Tenor/Giphy embed mapped to a small
real GIF); a message that is only the GIF's link has empty `text`/`html`, like Discord shows it.
A forwarded message shows the original's text, attachments and embeds; its `html` starts with a dim
`<i>Forwarded</i>` line (`render.forwarded_html`), it has no `reply` and no `raw` (forwards can't be edited).
`voice` is a voice message or audio attachment: `wave` is 40 digits 1–9 (Discord's waveform),
`opus` says it is OGG/Opus (direct mode can't play those).

`reactions` changes arrive as `edit` events with the whole message; an `edit` event is not by
itself an edit (`edited` says that).

`author.avatar`, `thumb` and guild `icon` are **relay-relative**: the phone prepends the relay base URL and appends `&key=…`.

## Events (long-poll)

The relay keeps a numbered log (last 2000 events). The phone holds one `/events` request open at a time:

1. Start with `epoch` + `seq` from `/bootstrap`.
2. `GET /events?since=<seq>&epoch=<epoch>&channel=<open channel>&timeout=25`
3. The response arrives as soon as there's something relevant, or after the timeout with `events: []`. Store the returned `seq`, handle events, repeat.
4. `reset: true` means the relay restarted (new epoch) or you fell out of the buffer: call `/bootstrap` again and reload the open channel.

`channel` filters: `msg`, `edit`, `del` and `typing` only arrive for the open channel; `unread`, `status`, `presence` and `tree` always arrive.

| type | fields |
|---|---|
| `msg` | `channel, message` |
| `edit` | `channel, message` |
| `del` | `channel, id` |
| `typing` | `channel, user, user_id` (show for ~9 s) |
| `unread` | `channel, guild, unread, mentions, has_unread, ping?{author, text, channel_name, id}`. `ping` = play the mention tone |
| `status` | `ready`: is the relay's Discord gateway connected? |
| `presence` | `status`: your status changed (on this or another device) |
| `tree` | guilds/channels changed: re-bootstrap |

## Sending

- Content 1–2000 chars. `:shortcode:` names as the phone shows them (`:thumbs_up:`) become the emoji, for sends and edits. `@Name` for someone who recently spoke in the channel becomes a real ping (`<@id>`). `@everyone`/`@here`/role pings are **never** sent from the phone (`allowed_mentions`).
- **Rate limit:** token bucket (default burst 4, then 1 per 1.5 s). Over the limit → `429 {"error":"rate_limited","retry_after":1.23}` + `Retry-After` header. The phone shows an inline hint and retries itself.
- **Idempotency:** send a client `nonce` (≤64 chars). Retrying a POST with the same nonce within 10 minutes returns the original message instead of posting twice. That makes "retry after a WLAN drop" safe. The nonce is also passed to Discord and echoed back on the gateway `msg` event, so the phone can swap its pending bubble for the real message.

## Unread semantics

The relay keeps a per-channel read marker (SQLite) and follows Discord's read state: a channel read on another device (`MESSAGE_ACK`) moves the marker and emits `unread`, and `POST /read` acks the channel on Discord too. On first sight of a channel, existing history counts as read. `unread`/`mentions` count cached messages newer than the marker (excluding your own); `has_unread` also uses Discord's `last_message_id`, so the dot is right even for history the relay never cached.
