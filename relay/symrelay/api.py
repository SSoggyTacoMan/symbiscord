"""HTTP API for the phone. Plain HTTP/1.1 + JSON, designed for Qt 4.7/4.8 XHR and PyS60.

Conventions:
  * Snowflake IDs are always strings (JS numbers lose precision past 2^53).
  * JSON is ASCII-only (\\uXXXX escapes) so no client ever trips over encodings.
  * Auth: X-Relay-Key header, or ?key= (QML Image elements cannot set headers).
  * Errors: {"error": "<code>", "detail": "..."} with a matching HTTP status.
"""

from __future__ import annotations

import hmac
import json
import logging

from aiohttp import BodyPartReader, web

from . import __version__
from .core import BackendError, RateLimited, Relay
from .media import MediaCache, allowed_gif_url, allowed_media_url, allowed_url, clamp_size

log = logging.getLogger("symrelay.api")

RELAY = web.AppKey("relay", Relay)
MEDIA = web.AppKey("media", MediaCache)
OPEN_PATHS = {"/health"}
LONGPOLL_MAX = 30.0


def jresp(data, status: int = 200, headers: dict | None = None) -> web.Response:
    body = json.dumps(data, ensure_ascii=True, separators=(",", ":"))
    return web.Response(
        text=body,
        status=status,
        content_type="application/json",
        headers={"Cache-Control": "no-store", **(headers or {})},
    )


def err(status: int, code: str, detail: str = "", **extra) -> web.Response:
    payload = {"error": code, **extra}
    if detail:
        payload["detail"] = detail
    return jresp(payload, status)


def _int(request: web.Request, name: str, required: bool = False) -> int | None:
    raw = request.query.get(name)
    if raw in (None, ""):
        if required:
            raise web.HTTPBadRequest(
                text=json.dumps({"error": "missing_param", "detail": name}), content_type="application/json"
            )
        return None
    try:
        return int(raw)
    except ValueError:
        raise web.HTTPBadRequest(
            text=json.dumps({"error": "bad_param", "detail": name}), content_type="application/json"
        )


async def _body(request: web.Request) -> dict:
    """Accept JSON bodies, and form-encoded ones for very old HTTP stacks."""
    if request.content_type == "application/x-www-form-urlencoded":
        return dict(await request.post())
    try:
        data = await request.json(loads=json.loads)
    except (json.JSONDecodeError, UnicodeDecodeError):
        raise web.HTTPBadRequest(text='{"error":"bad_json"}', content_type="application/json")
    if not isinstance(data, dict):
        raise web.HTTPBadRequest(text='{"error":"bad_json"}', content_type="application/json")
    return data


def _body_int(data: dict, name: str, required: bool = False) -> int | None:
    raw = data.get(name)
    if raw in (None, ""):
        if required:
            raise web.HTTPBadRequest(
                text=json.dumps({"error": "missing_param", "detail": name}), content_type="application/json"
            )
        return None
    try:
        return int(raw)
    except (TypeError, ValueError):
        raise web.HTTPBadRequest(
            text=json.dumps({"error": "bad_param", "detail": name}), content_type="application/json"
        )


@web.middleware
async def middleware(request: web.Request, handler):
    relay = request.app[RELAY]
    key = relay.config.relay_key
    if key and request.path not in OPEN_PATHS:
        given = request.headers.get("X-Relay-Key") or ""
        if not given and request.method in ("GET", "HEAD"):
            # ?key= exists only because QML Image can't send headers. Never for POSTs:
            # anything that changes state must carry the header.
            given = request.query.get("key") or ""
        if not hmac.compare_digest(given.encode(), key.encode()):
            return err(401, "bad_key", "missing or wrong X-Relay-Key")
    try:
        return await handler(request)
    except web.HTTPException:
        raise
    except RateLimited as e:
        # Body carries the precise float; the header is whole seconds per RFC 9110.
        return jresp(
            {"error": "rate_limited", "retry_after": e.retry_after},
            429,
            {"Retry-After": str(max(1, int(e.retry_after + 0.999)))},
        )
    except BackendError as e:
        return err(e.status, e.code, e.detail)
    except Exception:
        log.exception("unhandled error on %s", request.path)
        return err(500, "internal")


# ---------------------------------------------------------------------- handlers
async def health(request: web.Request) -> web.Response:
    relay = request.app[RELAY]
    key = relay.config.relay_key
    given = request.headers.get("X-Relay-Key") or request.query.get("key") or ""
    authed = not key or hmac.compare_digest(given.encode(), key.encode())
    data = {
        "ok": True,
        "app": "symrelay",
        "version": __version__,
        "auth_required": bool(key),
        "authed": authed,
    }
    if authed:
        data.update(ready=relay.backend.ready, me=relay.backend.me(), epoch=relay.hub.epoch, seq=relay.hub.seq)
    return jresp(data)


async def bootstrap(request: web.Request) -> web.Response:
    resp = jresp(request.app[RELAY].bootstrap())
    resp.enable_compression()
    return resp


async def guilds(request: web.Request) -> web.Response:
    return jresp({"guilds": request.app[RELAY].guild_list()})


async def channels(request: web.Request) -> web.Response:
    gid = _int(request, "guild", required=True)
    return jresp({"guild": str(gid), "channels": request.app[RELAY].channel_list(gid)})


async def get_messages(request: web.Request) -> web.Response:
    relay = request.app[RELAY]
    ch = _int(request, "channel", required=True)
    result = await relay.messages(
        ch,
        after=_int(request, "after"),
        before=_int(request, "before"),
        limit=_int(request, "limit") or 50,
    )
    resp = jresp({"channel": str(ch), **result})
    resp.enable_compression()
    return resp


async def post_message(request: web.Request) -> web.Response:
    data = await _body(request)
    ch = _body_int(data, "channel", required=True)
    msg = await request.app[RELAY].send(
        ch,
        str(data.get("content", "")),
        str(data["nonce"])[:64] if data.get("nonce") else None,
        _body_int(data, "reply_to"),
    )
    return jresp({"message": msg})


async def post_forward(request: web.Request) -> web.Response:
    data = await _body(request)
    msg = await request.app[RELAY].forward(
        _body_int(data, "channel", required=True),
        _body_int(data, "message", required=True),
        _body_int(data, "to", required=True),
        str(data["nonce"])[:64] if data.get("nonce") else None,
    )
    return jresp({"message": msg})


UPLOAD_MAX = 1024 * 1024        # the app sends at most ~900 KB (photos.h PHOTO_MAX_BYTES)
UPLOAD_FIELDS = ("channel", "content", "nonce", "reply_to")


async def _read_part(part, limit: int) -> bytes:
    buf = bytearray()
    while True:
        chunk = await part.read_chunk(64 * 1024)
        if not chunk:
            return bytes(buf)
        buf += chunk
        if len(buf) > limit:
            raise BackendError(413, "too_big", "at most " + str(limit // 1024) + " KB")


async def post_upload(request: web.Request) -> web.Response:
    """A photo from the phone: multipart/form-data with channel, content, nonce,
    reply_to and file. Read as a stream with its own limits (client_max_size only
    covers whole-body reads)."""
    if not request.content_type.startswith("multipart/form-data"):
        return err(400, "bad_upload", "multipart/form-data expected")
    reader = await request.multipart()
    fields: dict[str, str] = {}
    data = None
    parts = 0
    while True:
        part = await reader.next()
        if part is None:
            break
        parts += 1
        if parts > 8 or not isinstance(part, BodyPartReader):
            return err(400, "bad_upload")
        if part.name == "file" and data is None:
            data = await _read_part(part, UPLOAD_MAX)
        elif part.name in UPLOAD_FIELDS and part.name not in fields:
            fields[part.name] = (await _read_part(part, 8 * 1024)).decode("utf-8", "replace")
        else:
            return err(400, "bad_upload", "unexpected part")
    if not data:
        return err(400, "missing_param", "file")
    msg = await request.app[RELAY].send_photo(
        _body_int(fields, "channel", required=True),
        fields.get("content", ""),
        fields["nonce"][:64] if fields.get("nonce") else None,
        _body_int(fields, "reply_to"),
        data,
    )
    return jresp({"message": msg})


VOICE_MAX = 3 * 1024 * 1024      # a 5-minute AAC/AMR recording fits easily


async def post_voice(request: web.Request) -> web.Response:
    """A voice recording from the phone: multipart with channel, nonce, reply_to, file.
    Sent to Discord as a real voice message."""
    if not request.content_type.startswith("multipart/form-data"):
        return err(400, "bad_upload", "multipart/form-data expected")
    reader = await request.multipart()
    fields: dict[str, str] = {}
    data = None
    parts = 0
    while True:
        part = await reader.next()
        if part is None:
            break
        parts += 1
        if parts > 8 or not isinstance(part, BodyPartReader):
            return err(400, "bad_upload")
        if part.name == "file" and data is None:
            data = await _read_part(part, VOICE_MAX)
        elif part.name in UPLOAD_FIELDS and part.name not in fields:
            fields[part.name] = (await _read_part(part, 8 * 1024)).decode("utf-8", "replace")
        else:
            return err(400, "bad_upload", "unexpected part")
    if not data:
        return err(400, "missing_param", "file")
    msg = await request.app[RELAY].send_voice(
        _body_int(fields, "channel", required=True),
        fields["nonce"][:64] if fields.get("nonce") else None,
        _body_int(fields, "reply_to"),
        data,
    )
    return jresp({"message": msg})


async def get_voice(request: web.Request) -> web.Response:
    """A voice message or audio attachment as MP3, which the N8 can play."""
    url = request.query.get("u", "")
    if not allowed_url(url):
        return err(400, "bad_url", "only Discord CDN URLs are proxied")
    try:
        data = await request.app[MEDIA].voice(url)
    except Exception as e:
        log.warning("voice fetch failed for %s: %s", url, e)
        return err(502, "media_failed")
    return web.Response(body=data, content_type="audio/mpeg", headers={"Cache-Control": "private, max-age=604800"})


async def post_edit(request: web.Request) -> web.Response:
    data = await _body(request)
    msg = await request.app[RELAY].edit(
        _body_int(data, "channel", required=True),
        _body_int(data, "message", required=True),
        str(data.get("content", "")),
    )
    return jresp({"message": msg})


async def post_delete(request: web.Request) -> web.Response:
    data = await _body(request)
    await request.app[RELAY].delete(
        _body_int(data, "channel", required=True), _body_int(data, "message", required=True)
    )
    return jresp({"ok": True})


async def post_react(request: web.Request) -> web.Response:
    data = await _body(request)
    on = data.get("on", True)
    if request.content_type == "application/x-www-form-urlencoded":
        on = str(on).strip().lower() != "false"
    await request.app[RELAY].react(
        _body_int(data, "channel", required=True),
        _body_int(data, "message", required=True),
        str(data.get("emoji", ""))[:80],
        on is not False,
    )
    return jresp({"ok": True})


async def post_status(request: web.Request) -> web.Response:
    data = await _body(request)
    status = await request.app[RELAY].set_status(str(data.get("status", ""))[:16])
    return jresp({"status": status})


async def get_mentions(request: web.Request) -> web.Response:
    result = await request.app[RELAY].mentions(_int(request, "before"), _int(request, "limit") or 25)
    resp = jresp(result)
    resp.enable_compression()
    return resp


async def get_pins(request: web.Request) -> web.Response:
    resp = jresp(await request.app[RELAY].pins(_int(request, "channel", required=True)))
    resp.enable_compression()
    return resp


async def get_emojis(request: web.Request) -> web.Response:
    resp = jresp(await request.app[RELAY].emojis(_int(request, "channel", required=True)))
    resp.enable_compression()
    return resp


async def get_gifs(request: web.Request) -> web.Response:
    resp = jresp(await request.app[RELAY].gifs(request.query.get("q", "")))
    resp.enable_compression()
    return resp


async def post_typing(request: web.Request) -> web.Response:
    data = await _body(request)
    await request.app[RELAY].typing(_body_int(data, "channel", required=True))
    return jresp({"ok": True})


async def post_read(request: web.Request) -> web.Response:
    data = await _body(request)
    ch = _body_int(data, "channel", required=True)
    state = request.app[RELAY].mark_read(ch, _body_int(data, "message_id"))
    return jresp({"channel": str(ch), **state})


async def events(request: web.Request) -> web.Response:
    relay = request.app[RELAY]
    timeout = request.query.get("timeout")
    try:
        t = max(0.0, min(LONGPOLL_MAX, float(timeout))) if timeout else 25.0
    except ValueError:
        t = 25.0
    result = await relay.hub.wait(
        since=_int(request, "since") or 0,
        epoch=request.query.get("epoch"),
        channel=request.query.get("channel") or None,
        timeout=t,
    )
    return jresp(result)


def _image(data: bytes) -> web.Response:
    return web.Response(
        body=data, content_type="image/jpeg", headers={"Cache-Control": "public, max-age=604800"}
    )


async def media(request: web.Request) -> web.Response:
    url = request.query.get("u", "")
    if not allowed_media_url(url):
        return err(400, "bad_url", "only Discord CDN (and Tenor/Giphy) URLs are proxied")
    size = clamp_size(request.query.get("s"))
    try:
        data = await request.app[MEDIA].image(url, size, request.query.get("shape") == "circle")
    except Exception as e:
        log.warning("media fetch failed for %s: %s", url, e)
        return err(502, "media_failed")
    return _image(data)


async def gif(request: web.Request) -> web.Response:
    """An animated GIF shrunk for the phone (render.message_gif makes these paths)."""
    url = request.query.get("u", "")
    if not allowed_gif_url(url):
        return err(400, "bad_url", "only Discord, Tenor and Giphy GIFs are proxied")
    size = min(clamp_size(request.query.get("s"), 200), 240)
    try:
        data = await request.app[MEDIA].gif(url, size)
    except Exception as e:
        log.warning("gif fetch failed for %s: %s", url, e)
        return err(502, "media_failed")
    return web.Response(body=data, content_type="image/gif", headers={"Cache-Control": "public, max-age=604800"})


async def avatar(request: web.Request) -> web.Response:
    name = request.query.get("name", "?")[:32]
    return _image(await request.app[MEDIA].avatar(name, clamp_size(request.query.get("s"), 40)))


# ---------------------------------------------------------------------- sign-in
# The token itself never crosses this API, in either direction: QR sign-in happens
# between the relay and Discord, and the token fallback is a prompt on the server.
def _account(request: web.Request):
    acc = request.app[RELAY].account
    if acc is None:
        raise web.HTTPNotFound(text='{"error":"no_sign_in","detail":"demo mode"}', content_type="application/json")
    return acc


async def login_status(request: web.Request) -> web.Response:
    return jresp(_account(request).status())


async def login_qr_start(request: web.Request) -> web.Response:
    acc = _account(request)
    if acc.signed_in:
        return err(409, "already_signed_in")
    acc.qr.start()
    return jresp(acc.status())


async def login_token(request: web.Request) -> web.Response:
    data = await _body(request)
    acc = _account(request)
    await acc.sign_in_with_token(str(data.get("token", ""))[:200])
    return jresp(acc.status())


async def login_qr_png(request: web.Request) -> web.Response:
    png = _account(request).qr.png()
    if not png:
        return err(404, "no_qr")
    return web.Response(body=png, content_type="image/png", headers={"Cache-Control": "no-store"})


async def logout(request: web.Request) -> web.Response:
    data = await _body(request)
    if data.get("confirm") != "yes":
        return err(400, "confirm_required", 'send {"confirm":"yes"}')
    acc = _account(request)
    await acc.sign_out()
    return jresp(acc.status())


def make_app(relay: Relay, media_cache: MediaCache) -> web.Application:
    app = web.Application(middlewares=[middleware], client_max_size=64 * 1024)
    app[RELAY] = relay
    app[MEDIA] = media_cache
    r = app.router
    r.add_get("/health", health)
    r.add_get("/bootstrap", bootstrap)
    r.add_get("/guilds", guilds)
    r.add_get("/channels", channels)
    r.add_get("/messages", get_messages)
    r.add_post("/messages", post_message)
    r.add_post("/upload", post_upload)
    r.add_post("/typing", post_typing)
    r.add_post("/edit", post_edit)
    r.add_post("/delete", post_delete)
    r.add_post("/react", post_react)
    r.add_post("/forward", post_forward)
    r.add_post("/read", post_read)
    r.add_post("/status", post_status)
    r.add_get("/mentions", get_mentions)
    r.add_get("/pins", get_pins)
    r.add_get("/emojis", get_emojis)
    r.add_get("/gifs", get_gifs)
    r.add_get("/events", events)
    r.add_get("/media", media)
    r.add_get("/avatar", avatar)
    r.add_get("/gif", gif)
    r.add_get("/voice", get_voice)
    r.add_post("/voice", post_voice)
    r.add_get("/login", login_status)
    r.add_post("/login/qr", login_qr_start)
    r.add_get("/login/qr.png", login_qr_png)
    r.add_post("/login/token", login_token)
    r.add_post("/logout", logout)

    async def on_cleanup(app: web.Application) -> None:
        await app[MEDIA].close()

    app.on_cleanup.append(on_cleanup)
    return app
