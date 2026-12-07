import asyncio
import io
from types import SimpleNamespace

import discord
import pytest
from PIL import Image

from symrelay.api import make_app
from symrelay.config import Config
from symrelay.core import BackendError, Relay
from symrelay.demo import ME_ID, DemoBackend
from symrelay.discord_bridge import Bridge
from symrelay.media import MediaCache, allowed_url
from symrelay.ratelimit import TokenBucket
from symrelay.store import Store

KEY = "sekrit"
H = {"X-Relay-Key": KEY}
GENERAL = "930000000000000001"
EMPTY = "930000000000000012"


@pytest.fixture
async def env(aiohttp_client, tmp_path):
    cfg = Config(relay_key=KEY, send_burst=2, send_interval=60, media_cache=tmp_path / "m")
    backend = DemoBackend(autoplay=False, seed=1)
    relay = Relay(cfg, Store(":memory:"), backend)
    client = await aiohttp_client(make_app(relay, MediaCache(cfg.media_cache)))
    await backend.start(relay)
    return client, relay, backend


async def test_health_open_but_details_need_key(env):
    client, *_ = env
    r = await client.get("/health")
    body = await r.json()
    assert r.status == 200 and body["ok"] and body["auth_required"] and not body["authed"]
    assert "me" not in body
    body = await (await client.get("/health", headers=H)).json()
    assert body["authed"] and body["ready"] and body["me"]["id"] == str(ME_ID)


async def test_auth_header_or_query(env):
    client, *_ = env
    assert (await client.get("/guilds")).status == 401
    assert (await client.get("/guilds", headers={"X-Relay-Key": "nope"})).status == 401
    assert (await client.get("/guilds", headers=H)).status == 200
    assert (await client.get("/guilds?key=" + KEY)).status == 200


async def test_bootstrap_shape_and_string_ids(env):
    client, *_ = env
    body = await (await client.get("/bootstrap", headers=H)).json()
    assert body["epoch"] and isinstance(body["seq"], int)
    g = next(g for g in body["guilds"] if g["id"] != "0")  # "0" = DMs
    assert isinstance(g["id"], str) and g["channels"]
    ch = g["channels"][0]
    assert {"id", "name", "unread", "mentions", "has_unread"} <= ch.keys()
    assert "last_message_id" not in ch
    # First sight: everything already there counts as read.
    assert ch["unread"] == 0 and not ch["has_unread"]


async def test_messages_latest_before_after(env):
    client, *_ = env
    body = await (await client.get(f"/messages?channel={GENERAL}&limit=10", headers=H)).json()
    msgs = body["messages"]
    assert len(msgs) == 10 and body["more_before"]
    ids = [int(m["id"]) for m in msgs]
    assert ids == sorted(ids)
    m = msgs[0]
    assert {"id", "author", "text", "html", "ts", "mine", "highlight"} <= m.keys()

    older = (await (await client.get(f"/messages?channel={GENERAL}&before={ids[0]}&limit=5", headers=H)).json())["messages"]
    assert len(older) == 5 and int(older[-1]["id"]) < ids[0]

    newer = (await (await client.get(f"/messages?channel={GENERAL}&after={ids[-1]}", headers=H)).json())["messages"]
    assert newer == []


async def test_short_channel_has_no_older_history(env):
    client, _, backend = env
    cid, msgs = next((c, m) for c, m in backend._history.items() if 0 < len(m) < 50)
    body = await (await client.get(f"/messages?channel={cid}&limit=50", headers=H)).json()
    assert len(body["messages"]) == len(msgs)
    assert not body["more_before"], "a channel shorter than one page has nothing older"


async def test_empty_channel_and_unknown_channel(env):
    client, *_ = env
    body = await (await client.get(f"/messages?channel={EMPTY}", headers=H)).json()
    assert body["messages"] == []
    r = await client.get("/messages?channel=123", headers=H)
    assert r.status == 404 and (await r.json())["error"] == "unknown_channel"
    r = await client.get("/messages?channel=abc", headers=H)
    assert r.status == 400


async def test_send_publishes_event_and_dedupes_nonce(env):
    client, relay, _ = env
    seq0 = relay.hub.seq
    payload = {"channel": GENERAL, "content": "hello from the N8", "nonce": "n-1"}
    r1 = await client.post("/messages", json=payload, headers=H)
    assert r1.status == 200
    m1 = (await r1.json())["message"]
    assert m1["mine"] and m1["nonce"] == "n-1" and m1["text"] == "hello from the N8"

    # Same nonce again (phone retry after a WLAN drop): same message, no repost, no token spent.
    r2 = await client.post("/messages", json=payload, headers=H)
    assert (await r2.json())["message"]["id"] == m1["id"]

    ev = await (await client.get(f"/events?since={seq0}&epoch={relay.hub.epoch}&channel={GENERAL}&timeout=0", headers=H)).json()
    types = [e["type"] for e in ev["events"]]
    assert types.count("msg") == 1 and "unread" in types


async def test_send_rate_limit_returns_429(env):
    client, *_ = env
    for i in range(2):  # burst of 2 in the fixture
        r = await client.post("/messages", json={"channel": GENERAL, "content": f"m{i}"}, headers=H)
        assert r.status == 200
    r = await client.post("/messages", json={"channel": GENERAL, "content": "spam"}, headers=H)
    body = await r.json()
    assert r.status == 429 and body["error"] == "rate_limited" and body["retry_after"] > 0
    assert int(r.headers["Retry-After"]) >= 1


async def test_send_validation_and_backend_error(env):
    client, *_ = env
    r = await client.post("/messages", json={"channel": GENERAL, "content": "   "}, headers=H)
    assert r.status == 400 and (await r.json())["error"] == "empty_message"
    r = await client.post("/messages", json={"channel": GENERAL, "content": "x" * 2001}, headers=H)
    assert r.status == 400
    r = await client.post("/messages", data="not json", headers={**H, "Content-Type": "application/json"})
    assert r.status == 400
    r = await client.post("/messages", json={"channel": GENERAL, "content": "/fail", "nonce": "f"}, headers=H)
    assert r.status == 403 and (await r.json())["error"] == "forbidden"


async def test_form_encoded_send_for_old_stacks(env):
    client, *_ = env
    r = await client.post("/messages", data={"channel": GENERAL, "content": "from pys60"}, headers=H)
    assert r.status == 200 and (await r.json())["message"]["text"] == "from pys60"


async def test_longpoll_wakes_on_new_message(env):
    client, relay, backend = env
    seq, epoch = relay.hub.seq, relay.hub.epoch

    async def later():
        await asyncio.sleep(0.2)
        backend._post(int(GENERAL), backend._make(int(GENERAL), 910000000000000001, "ping <@%d>" % ME_ID))

    asyncio.create_task(later())
    r = await client.get(f"/events?since={seq}&epoch={epoch}&channel={GENERAL}&timeout=5", headers=H)
    ev = await r.json()
    msg = next(e for e in ev["events"] if e["type"] == "msg")
    assert msg["message"]["highlight"] is True
    assert "@you" in msg["message"]["text"]
    unread = next(e for e in ev["events"] if e["type"] == "unread")
    assert unread["unread"] == 1 and unread["mentions"] == 1 and unread["ping"]["author"] == "Aino"


async def test_events_filter_other_channel_bodies(env):
    client, relay, backend = env
    seq, epoch = relay.hub.seq, relay.hub.epoch
    other = 930000000000000002
    backend._post(other, backend._make(other, 910000000000000002, "elsewhere"))
    ev = await (await client.get(f"/events?since={seq}&epoch={epoch}&channel={GENERAL}&timeout=0", headers=H)).json()
    assert [e["type"] for e in ev["events"]] == ["unread"]


async def test_events_reset_on_epoch_mismatch_and_timeout(env):
    client, relay, _ = env
    ev = await (await client.get("/events?since=0&epoch=stale&timeout=0", headers=H)).json()
    assert ev["reset"] is True and ev["epoch"] == relay.hub.epoch
    ev = await (await client.get(f"/events?since={relay.hub.seq}&epoch={relay.hub.epoch}&timeout=0.2", headers=H)).json()
    assert ev["events"] == [] and "reset" not in ev


async def test_mark_read_clears_unread(env):
    client, relay, backend = env
    g = int(GENERAL)
    await client.get(f"/messages?channel={GENERAL}", headers=H)
    for _ in range(3):
        backend._post(g, backend._make(g, 910000000000000003, "unread one"))
    ch = next(c for c in (await (await client.get("/channels?guild=920000000000000001", headers=H)).json())["channels"] if c["id"] == GENERAL)
    assert ch["unread"] == 3 and ch["has_unread"]
    r = await client.post("/read", json={"channel": GENERAL}, headers=H)
    assert (await r.json())["unread"] == 0


async def test_at_name_becomes_real_mention(env):
    client, relay, _ = env
    await client.get(f"/messages?channel={GENERAL}", headers=H)
    r = await client.post("/messages", json={"channel": GENERAL, "content": "hi @aino and @nobody"}, headers=H)
    m = (await r.json())["message"]
    assert m["text"] == "hi @Aino and @nobody"
    assert "<b>@Aino</b>" in m["html"]


async def test_media_rejects_non_discord_urls(env):
    client, *_ = env
    for u in ["http://cdn.discordapp.com/x.png", "https://evil.com/x.png", "https://cdn.discordapp.com.evil.com/a",
              "file:///etc/passwd", "https://169.254.169.254/latest"]:
        r = await client.get("/media", params={"u": u}, headers=H)
        assert r.status == 400, u
    assert allowed_url("https://cdn.discordapp.com/avatars/1/a.png")
    assert allowed_url("https://images-ext-1.discordapp.net/external/x")


async def test_letter_avatar_is_small_jpeg(env):
    client, *_ = env
    r = await client.get("/avatar?name=Aino&s=40", headers=H)
    assert r.status == 200 and r.content_type == "image/jpeg"
    img = Image.open(io.BytesIO(await r.read()))
    assert img.size == (40, 40)


def test_token_bucket():
    t = [0.0]
    b = TokenBucket(2, 1.5, clock=lambda: t[0])
    assert b.take() == 0 and b.take() == 0
    assert b.take() == 1.5
    t[0] = 1.5
    assert b.take() == 0


async def _events(client, relay, seq):
    q = f"/events?since={seq}&epoch={relay.hub.epoch}&channel={GENERAL}&timeout=0"
    return (await (await client.get(q, headers=H)).json())["events"]


async def test_edit_own_message(env):
    client, relay, _ = env
    m = (await (await client.post("/messages", json={"channel": GENERAL, "content": "typo"}, headers=H)).json())["message"]
    seq = relay.hub.seq
    r = await client.post("/edit", json={"channel": GENERAL, "message": m["id"], "content": "fixed"}, headers=H)
    assert r.status == 200
    out = (await r.json())["message"]
    assert out["id"] == m["id"] and out["text"] == "fixed" and out["edited"]
    ev = await _events(client, relay, seq)
    assert [e["message"]["text"] for e in ev if e["type"] == "edit"] == ["fixed"]
    assert relay.store.get(int(m["id"]))["text"] == "fixed"


async def test_edit_and_delete_refuse_other_peoples_messages(env):
    client, relay, _ = env
    body = await (await client.get(f"/messages?channel={GENERAL}&limit=50", headers=H)).json()
    theirs = next(m for m in body["messages"] if not m["mine"])
    r = await client.post("/edit", json={"channel": GENERAL, "message": theirs["id"], "content": "x"}, headers=H)
    assert r.status == 403 and (await r.json())["error"] == "not_yours"
    r = await client.post("/delete", json={"channel": GENERAL, "message": theirs["id"]}, headers=H)
    assert r.status == 403
    r = await client.post("/delete", json={"channel": GENERAL, "message": "1"}, headers=H)
    assert r.status == 404
    r = await client.post("/edit", json={"channel": GENERAL, "content": "x"}, headers=H)
    assert r.status == 400


async def test_delete_own_message(env):
    client, relay, backend = env
    m = (await (await client.post("/messages", json={"channel": GENERAL, "content": "oops"}, headers=H)).json())["message"]
    seq = relay.hub.seq
    r = await client.post("/delete", json={"channel": GENERAL, "message": m["id"]}, headers=H)
    assert r.status == 200
    assert [e["id"] for e in await _events(client, relay, seq) if e["type"] == "del"] == [m["id"]]
    assert relay.store.get(int(m["id"])) is None
    assert all(x["id"] != m["id"] for x in backend._history[int(GENERAL)])


async def test_reactions_add_remove_and_others(env):
    client, relay, _ = env
    body = await (await client.get(f"/messages?channel={GENERAL}&limit=5", headers=H)).json()
    mid = body["messages"][-1]["id"]
    seq = relay.hub.seq
    r = await client.post("/react", json={"channel": GENERAL, "message": mid, "emoji": "👍"}, headers=H)
    assert r.status == 200
    ev = [e for e in await _events(client, relay, seq) if e["type"] == "edit"]
    assert ev[-1]["message"]["reactions"] == [{"key": "👍", "label": ":thumbs_up:", "n": 1, "me": True}]
    assert not ev[-1]["message"]["edited"], "a reaction is not an edit"

    # Someone else adds the same emoji, then a custom one; our echo is not counted twice.
    from symrelay.render import reaction
    relay.ingest_reaction(int(GENERAL), int(mid), reaction("👍", None, 1, False), 1, False)
    relay.ingest_reaction(int(GENERAL), int(mid), reaction("👍", None, 1, False), 1, True)
    relay.ingest_reaction(int(GENERAL), int(mid), reaction("pepe", 42, 1, False), 1, False)
    rx = relay.store.get(int(mid))["reactions"]
    assert [(x["key"], x["n"], x["me"]) for x in rx] == [("👍", 2, True), ("pepe:42", 1, False)]

    r = await client.post("/react", json={"channel": GENERAL, "message": mid, "emoji": "👍", "on": False}, headers=H)
    assert r.status == 200
    rx = relay.store.get(int(mid))["reactions"]
    assert [(x["key"], x["n"], x["me"]) for x in rx] == [("👍", 1, False), ("pepe:42", 1, False)]

    relay.ingest_reaction_clear(int(GENERAL), int(mid), "pepe:42")
    assert [x["key"] for x in relay.store.get(int(mid))["reactions"]] == ["👍"]
    relay.ingest_reaction_clear(int(GENERAL), int(mid))
    assert relay.store.get(int(mid))["reactions"] == []


async def test_form_reaction_removal_is_persisted_in_demo_history(env):
    client, relay, backend = env
    page = await (await client.get(f"/messages?channel={GENERAL}", headers=H)).json()
    mid, newer = (msg["id"] for msg in page["messages"][:2])
    fields = {"channel": GENERAL, "message": mid, "emoji": "👍"}

    assert (await client.post("/react", data=fields, headers=H)).status == 200
    older = await backend.history(int(GENERAL), 1, before=int(newer))
    assert older[0]["id"] == mid
    assert older[0]["reactions"] == [{"key": "👍", "label": ":thumbs_up:", "n": 1, "me": True}]

    assert (await client.post("/react", data={**fields, "on": "false"}, headers=H)).status == 200
    assert relay.store.get(int(mid))["reactions"] == []
    older = await backend.history(int(GENERAL), 1, before=int(newer))
    assert older[0]["reactions"] == []


async def test_react_validates_the_emoji(env):
    client, *_ = env
    body = await (await client.get(f"/messages?channel={GENERAL}&limit=5", headers=H)).json()
    mid = body["messages"][-1]["id"]
    for bad in ["", "../../users/@me", "a/b", "x" * 40, "name:notanid"]:
        r = await client.post("/react", json={"channel": GENERAL, "message": mid, "emoji": bad}, headers=H)
        assert r.status == 400, bad
    r = await client.post("/react", json={"channel": GENERAL, "message": "1", "emoji": "👍"}, headers=H)
    assert r.status == 404


async def test_own_messages_carry_editable_raw_and_shortcodes_become_emoji(env):
    client, relay, backend = env
    sent = []
    real_send = backend.send

    async def spy(channel_id, content, nonce, reply_to):
        sent.append(content)
        return await real_send(channel_id, content, nonce, reply_to)

    backend.send = spy
    r = await client.post("/messages", json={"channel": GENERAL, "content": ":thumbs_up: at 12:30:45 :nope:"}, headers=H)
    m = (await r.json())["message"]
    assert sent == ["👍 at 12:30:45 :nope:"]
    assert m["raw"] == ":thumbs_up: at 12:30:45 :nope:"
    body = await (await client.get(f"/messages?channel={GENERAL}&limit=50", headers=H)).json()
    assert all("raw" not in x for x in body["messages"] if not x["mine"])


async def test_set_status(env):
    client, relay, backend = env
    seq = relay.hub.seq
    r = await client.post("/status", json={"status": "dnd"}, headers=H)
    assert r.status == 200 and (await r.json())["status"] == "dnd"
    assert backend.me()["status"] == "dnd"
    body = await (await client.get("/bootstrap", headers=H)).json()
    assert body["me"]["status"] == "dnd"
    ev = await _events(client, relay, seq)
    assert [e["status"] for e in ev if e["type"] == "presence"] == ["dnd"]
    r = await client.post("/status", json={"status": "away"}, headers=H)
    assert r.status == 400 and (await r.json())["error"] == "bad_status"


async def test_mentions_inbox_newest_first_with_where(env):
    client, relay, backend = env
    gen, dm = int(GENERAL), 940000000000000001
    uid = next(iter(backend._history[gen][0:1]))["author"]["id"]
    a = backend._make(gen, int(uid), "hey <@" + str(ME_ID) + "> look")
    backend._post(gen, a)
    b = backend._make(dm, 910000000000000001, "psst")
    backend._post(dm, b)
    body = await (await client.get("/mentions?limit=2", headers=H)).json()
    ids = [m["id"] for m in body["messages"]]
    assert ids == [b["id"], a["id"]] and body["more"]
    assert body["messages"][0]["where"] == "@Aino"
    assert body["messages"][1]["where"] == "#general · Nokia Nostalgia"
    older = await (await client.get("/mentions?before=" + a["id"], headers=H)).json()
    assert all(int(m["id"]) < int(a["id"]) for m in older["messages"])
    assert body["next"] == a["id"]


async def test_mentions_next_skips_past_hidden_channels(env):
    client, _, backend = env
    shown = backend._make(int(GENERAL), 910000000000000001, "<@" + str(ME_ID) + "> hi")
    hidden_id = int(shown["id"]) + 1
    hidden = SimpleNamespace(id=hidden_id, channel=SimpleNamespace(id=123))
    visible = SimpleNamespace(id=int(shown["id"]), channel=SimpleNamespace(id=int(GENERAL)))

    async def recent_mentions(limit, before):
        for item in [m for m in (hidden, visible) if m.id < getattr(before, "id", hidden_id + 1)][:limit]:
            yield item

    bridge = SimpleNamespace(
        client=SimpleNamespace(recent_mentions=recent_mentions,
                               get_channel=lambda cid: cid if cid == int(GENERAL) else None),
        _readable=lambda _: True, render=lambda _: shown,
    )

    async def mentions(before, limit):
        return await Bridge.mentions(bridge, before, limit)

    backend.mentions = mentions
    body = await (await client.get("/mentions?limit=1", headers=H)).json()
    assert body == {"messages": [], "more": True, "next": str(hidden_id)}
    older = await (await client.get(f"/mentions?limit=2&before={hidden_id}", headers=H)).json()
    assert [m["id"] for m in older["messages"]] == [shown["id"]]
    assert not older["more"] and older["next"] == shown["id"]


async def test_pins(env):
    client, relay, backend = env
    body = await (await client.get(f"/pins?channel={GENERAL}", headers=H)).json()
    assert body["channel"] == GENERAL
    assert [m["id"] for m in body["messages"]] == list(reversed(backend._pinned[int(GENERAL)]))
    r = await client.get("/pins?channel=123", headers=H)
    assert r.status == 404
    r = await client.get("/pins", headers=H)
    assert r.status == 400


async def test_forward(env):
    client, relay, backend = env
    src = await backend.send_photo(int(GENERAL), "original caption", None, None, b"demo photo", "photo.jpg")
    body = {"channel": GENERAL, "message": src["id"], "to": EMPTY, "nonce": "fwd-1"}
    r = await client.post("/forward", json=body, headers=H)
    assert r.status == 200
    msg = (await r.json())["message"]
    assert msg["channel"] == EMPTY and msg["mine"] and "raw" not in msg
    assert msg["text"] == src["text"]
    assert msg["attachments"] == src["attachments"]
    assert msg["html"].startswith('<font color="#949ba4"><i>Forwarded</i></font>')
    # The same nonce again is the same forward, not a second one.
    again = await (await client.post("/forward", json=body, headers=H)).json()
    assert again["message"]["id"] == msg["id"]
    assert sum(1 for m in backend._history[int(EMPTY)] if m["id"] == msg["id"]) == 1
    # Forwarding a forward passes the original on under one label, not two.
    again2 = await (await client.post("/forward", json={"channel": EMPTY, "message": msg["id"], "to": GENERAL,
                                                       "nonce": "fwd-4"}, headers=H)).json()
    assert again2["message"]["html"] == msg["html"]
    relay.bucket.tokens = relay.bucket.capacity  # the checks below are about refusals, not the limit
    bad = dict(body, to="123", nonce="fwd-2")
    assert (await client.post("/forward", json=bad, headers=H)).status == 404
    gone = dict(body, message="1", nonce="fwd-3")
    assert (await client.post("/forward", json=gone, headers=H)).status == 404
    assert (await client.post("/forward", json={"channel": GENERAL}, headers=H)).status == 400

async def test_demo_reforward_preserves_media_and_single_label(env):
    client, _, backend = env
    source = backend._history[int(GENERAL)][-1]
    source.update(attachments=[{"name": "voice-message.ogg"}], embeds=[{"title": "A clip"}],
                  gif={"src": "/gif?u=demo"}, voice={"src": "/voice?u=demo", "secs": 2})
    body = {"channel": GENERAL, "message": source["id"], "to": EMPTY, "nonce": "first"}
    first = (await (await client.post("/forward", json=body, headers=H)).json())["message"]
    body = {"channel": EMPTY, "message": first["id"], "to": GENERAL, "nonce": "second"}
    second = (await (await client.post("/forward", json=body, headers=H)).json())["message"]
    for field in ("text", "attachments", "embeds", "gif", "voice"):
        assert first[field] == second[field] == source[field]
    assert first["html"] == second["html"] == '<font color="#949ba4"><i>Forwarded</i></font><br>' + source["html"]
    assert "raw" not in second


@pytest.mark.parametrize("accepted_before_error", [False, True])
async def test_bridge_forward_retry_uses_upstream_nonce(env, monkeypatch, accepted_before_error):
    _, relay, backend = env
    calls, accepted = [], {}
    nonce = "a forward nonce longer than 25 characters"
    channel_id, message_id, to_channel = int(GENERAL), 100, int(EMPTY)

    async def request(route, *, json):
        assert route.method == "POST" and route.url.endswith(f"/channels/{to_channel}/messages")
        assert json["message_reference"] == {
            "type": 1, "message_id": message_id, "channel_id": channel_id, "fail_if_not_exists": True,
        }
        assert json["enforce_nonce"] is True
        upstream_nonce = json["nonce"]
        assert 0 < len(upstream_nonce) <= 25
        calls.append(upstream_nonce)
        if len(calls) > 1 or accepted_before_error:
            accepted.setdefault(upstream_nonce, {"id": "new-forward"})
        if len(calls) == 1:
            raise discord.HTTPException(SimpleNamespace(status=502, reason="Bad Gateway"), "lost response")
        return accepted[upstream_nonce]

    bridge = Bridge.__new__(Bridge)
    bridge.client = SimpleNamespace(http=SimpleNamespace(request=request), _connection=None)
    bridge._channel = lambda cid: SimpleNamespace(id=cid, get_partial_message=lambda mid: SimpleNamespace(
        to_reference=lambda *, type: discord.MessageReference(message_id=mid, channel_id=cid, type=type)))
    bridge.channel_info = backend.channel_info
    bridge.render = lambda message: message
    monkeypatch.setattr(discord, "Message", lambda *, state, channel, data: data)
    relay.backend = bridge

    with pytest.raises(BackendError, match="lost response"):
        await relay.forward(channel_id, message_id, to_channel, nonce)
    assert await relay.forward(channel_id, message_id, to_channel, nonce) == {"id": "new-forward"}
    assert await relay.forward(channel_id, message_id, to_channel, nonce) == {"id": "new-forward"}
    assert len(calls) == 2 and calls[0] == calls[1]
    assert len(accepted) == 1



async def test_forward_and_send_share_rate_limit(env):
    client, _, backend = env
    src = backend._history[int(GENERAL)][-1]
    body = {"channel": GENERAL, "message": src["id"], "to": EMPTY, "nonce": "shared-limit"}

    first = await client.post("/forward", json=body, headers=H)
    assert first.status == 200
    forwarded = (await first.json())["message"]

    sent = await client.post("/messages", json={"channel": GENERAL, "content": "ordinary send"}, headers=H)
    assert sent.status == 200
    retry = await client.post("/forward", json=body, headers=H)
    assert retry.status == 200
    assert (await retry.json())["message"] == forwarded

    limited = await client.post("/forward", json=dict(body, nonce="new-forward"), headers=H)
    assert limited.status == 429
    error = await limited.json()
    assert error["error"] == "rate_limited" and error["retry_after"] > 0
    assert [m["id"] for m in backend._history[int(EMPTY)]] == [forwarded["id"]]


async def test_forward_retry_after_source_access_changes(env, monkeypatch):
    client, _, backend = env
    source = backend._history[int(GENERAL)][-1]
    body = {"channel": GENERAL, "message": source["id"], "to": EMPTY, "nonce": "source-access"}
    first = await client.post("/forward", json=body, headers=H)
    assert first.status == 200

    inaccessible = {int(GENERAL)}
    lookup = backend.channel_info
    monkeypatch.setattr(backend, "channel_info", lambda cid: None if cid in inaccessible else lookup(cid))
    retry = await client.post("/forward", json=body, headers=H)
    assert retry.status == 200 and await retry.json() == await first.json()
    assert (await client.post("/forward", json=dict(body, nonce="fresh"), headers=H)).status == 404

    inaccessible.add(int(EMPTY))
    assert (await client.post("/forward", json=body, headers=H)).status == 404


async def test_emojis(env):
    client, relay, backend = env
    body = await (await client.get(f"/emojis?channel={GENERAL}", headers=H)).json()
    assert body == {"channel": GENERAL, "emojis": [
        {"key": "n8:950000000000000002", "label": ":n8:", "animated": False},
        {"key": "nokia_tune:950000000000000001", "label": ":nokia_tune:", "animated": False},
        {"key": "spinning_snake:950000000000000003", "label": ":spinning_snake:", "animated": True},
    ]}
    dm = await (await client.get("/emojis?channel=940000000000000001", headers=H)).json()
    assert dm["emojis"] == []
    assert (await client.get("/emojis?channel=123", headers=H)).status == 404
    assert (await client.get("/emojis", headers=H)).status == 400


def _jpeg(size=(64, 48), exif: bytes | None = None) -> bytes:
    buf = io.BytesIO()
    img = Image.new("RGB", size, (200, 30, 30))
    if exif is not None:
        img.save(buf, "JPEG", exif=exif)
    else:
        img.save(buf, "JPEG")
    return buf.getvalue()


def _form(fields: dict, data: bytes | None, filename="photo.jpg"):
    import aiohttp
    form = aiohttp.MultipartWriter("form-data")
    for k, v in fields.items():
        form.append(v).set_content_disposition("form-data", name=k)
    if data is not None:
        part = form.append(data, {"Content-Type": "image/jpeg"})
        part.set_content_disposition("form-data", name="file", filename=filename)
    return form


async def test_upload_photo_posts_and_strips_exif(env):
    client, relay, backend = env
    ex = Image.Exif()
    ex[0x010F] = "Nokia"          # Make
    ex[0x8825] = {2: (60.0, 10.0, 0.0)}  # GPS info (latitude)
    data = _jpeg(exif=ex.tobytes())
    r = await client.post("/upload", data=_form({"channel": GENERAL, "content": "look :fire:", "nonce": "n1"}, data),
                          headers=H)
    assert r.status == 200, await r.text()
    msg = (await r.json())["message"]
    assert msg["mine"] and msg["text"] == "look :fire:" and msg["attachments"][0]["name"] == "photo.jpg"
    sent = backend.last_photo
    with Image.open(io.BytesIO(sent)) as im:
        assert im.format == "JPEG" and not im.info.get("exif")
    # the same nonce again: the same message, nothing posted twice
    before = len(backend._history[int(GENERAL)])
    r = await client.post("/upload", data=_form({"channel": GENERAL, "nonce": "n1"}, data), headers=H)
    assert (await r.json())["message"]["id"] == msg["id"]
    assert len(backend._history[int(GENERAL)]) == before


async def test_upload_clean_jpeg_passes_through(env):
    client, relay, backend = env
    data = _jpeg()
    r = await client.post("/upload", data=_form({"channel": GENERAL}, data), headers=H)
    assert r.status == 200
    assert backend.last_photo == data


async def test_upload_refusals(env):
    client, relay, backend = env
    r = await client.post("/upload", data=_form({"channel": GENERAL}, b"not a picture"), headers=H)
    assert r.status == 400 and (await r.json())["error"] == "bad_photo"
    r = await client.post("/upload", data=_form({"channel": GENERAL}, None), headers=H)
    assert r.status == 400 and (await r.json())["error"] == "missing_param"
    r = await client.post("/upload", data=_form({"channel": GENERAL}, b"\xff" * (1024 * 1024 + 10)), headers=H)
    assert r.status == 413
    r = await client.post("/upload", data=_form({"channel": "123"}, _jpeg()), headers=H)
    assert r.status == 404
    r = await client.post("/upload", json={"channel": GENERAL}, headers=H)
    assert r.status == 400 and (await r.json())["error"] == "bad_upload"
    r = await client.post("/upload", data=_form({"channel": GENERAL, "evil": "x"}, _jpeg()), headers=H)
    assert r.status == 400
    r = await client.post("/upload", data=_form({"channel": GENERAL}, _jpeg()))
    assert r.status == 401
    gif = io.BytesIO()
    Image.new("RGB", (4, 4)).save(gif, "GIF")
    r = await client.post("/upload", data=_form({"channel": GENERAL}, gif.getvalue()), headers=H)
    assert r.status == 400 and (await r.json())["error"] == "bad_photo"


async def test_upload_admission_skips_processing_retries_and_rate_limits(env, monkeypatch):
    from symrelay import core

    _, relay, _ = env
    seen = []
    monkeypatch.setattr(core, "clean_photo", lambda data: seen.append(data) or data)
    cid = int(GENERAL)
    first = await relay.send_photo(cid, "", "same", None, b"first")
    retry = await relay.send_photo(cid, "", "same", None, b"retry")
    assert retry == first
    await relay.send_photo(cid, "", "next", None, b"second")
    with pytest.raises(core.RateLimited):
        await relay.send_photo(cid, "", "limited", None, b"third")
    assert seen == [b"first", b"second"]


async def test_upload_cannot_dispatch_after_session_reset(env, monkeypatch):
    from symrelay import core

    _, relay, backend = env
    cid = int(GENERAL)
    original = len(backend._history[cid])

    async def reset_during_preparation(fn, data):
        relay.reset_session()
        return data

    monkeypatch.setattr(core.asyncio, "to_thread", reset_during_preparation)
    with pytest.raises(BackendError, match="sign-in changed"):
        await relay.send_photo(cid, "", "old", None, b"photo")
    assert len(backend._history[cid]) == original


async def test_upload_removes_xmp_and_demo_caption_edit_preserves_attachment(env):
    _, relay, backend = env
    xmp = b"http://ns.adobe.com/xap/1.0/\0<x:xmpmeta>private</x:xmpmeta>"
    jpeg = _jpeg()
    photo = jpeg[:2] + b"\xff\xe1" + (len(xmp) + 2).to_bytes(2, "big") + xmp + jpeg[2:]
    cid = int(GENERAL)
    sent = await relay.send_photo(cid, "caption", None, None, photo)
    assert xmp not in backend.last_photo
    mid = int(sent["id"])
    edited = await relay.edit(cid, mid, "new caption")
    assert edited["attachments"] == sent["attachments"]
    assert relay.store.get(mid) == edited
    assert backend._find(cid, mid) == edited


async def test_gif_proxy_only_known_hosts(env):
    client, *_ = env
    for u in ("https://example.com/a.gif", "http://media.tenor.com/x/a.gif", "https://media.tenor.com/x/a.mp4"):
        r = await client.get("/gif", params={"u": u}, headers=H)
        assert r.status == 400, u
    # Tenor stills are fine for /media (GIF picker previews), other hosts are not.
    from symrelay.media import allowed_media_url
    assert allowed_media_url("https://media.tenor.com/abcAAAAe/x.png")
    assert not allowed_media_url("https://tenor.com.evil.net/x.png")


async def test_gif_search_for_the_picker(env):
    client, *_ = env
    body = await (await client.get("/gifs", params={"q": "  happy   cat "}, headers=H)).json()
    assert body["query"] == "happy cat" and len(body["gifs"]) == 3
    g = body["gifs"][0]
    assert g["url"].startswith("https://tenor.com/view/")
    assert g["preview"].startswith("/media?s=112&u=") and g["src"].startswith("/gif?s=200&u=")
    assert "AAAAM" in g["src"]   # the small rendition, not the full GIF


@pytest.mark.skipif(not __import__("shutil").which("ffmpeg"), reason="ffmpeg missing")
async def test_voice_recording_becomes_a_voice_message(env, tmp_path):
    import subprocess

    from aiohttp import FormData

    client, relay, backend = env
    rec = tmp_path / "rec.m4a"
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "sine=f=300:d=1.5", "-c:a", "aac", str(rec)],
                   check=True)

    def form(nonce):
        f = FormData()
        f.add_field("channel", GENERAL)
        f.add_field("nonce", nonce)
        f.add_field("file", rec.read_bytes(), filename="voice.m4a", content_type="audio/mp4")
        return f

    r = await client.post("/voice", data=form("v1"), headers=H)
    body = await r.json()
    assert r.status == 200, body
    ogg, secs, wave = backend.last_voice
    assert ogg[:4] == b"OggS" and 1.3 < secs < 1.7 and len(wave) > 10
    assert body["message"]["voice"]["secs"] == 2 and body["message"]["text"] == ""
    # Same nonce again: no second voice message.
    backend.last_voice = None
    r = await client.post("/voice", data=form("v1"), headers=H)
    assert r.status == 200 and backend.last_voice is None
    # Not audio at all.
    bad = FormData()
    bad.add_field("channel", GENERAL)
    bad.add_field("file", b"not audio", filename="x.m4a")
    r = await client.post("/voice", data=bad, headers=H)
    assert r.status == 400 and (await r.json())["error"] == "bad_audio"


async def test_voice_playback_only_from_discord(env):
    client, *_ = env
    r = await client.get("/voice", params={"u": "https://example.com/a.ogg"}, headers=H)
    assert r.status == 400


def test_voice_mapping():
    import base64

    from symrelay.render import message_voice

    v = message_voice([{"filename": "voice-message.ogg", "content_type": "audio/ogg", "duration_secs": 2.5,
                        "url": "https://cdn.discordapp.com/x/voice-message.ogg",
                        "waveform": base64.b64encode(bytes([0, 255] * 20)).decode()}])
    assert v["opus"] and v["secs"] == 3 and len(v["wave"]) == 40 and set(v["wave"]) == {"1", "9"}
    assert v["src"] == "/voice?u=https%3A%2F%2Fcdn.discordapp.com%2Fx%2Fvoice-message.ogg"
    m4a = message_voice([{"filename": "v.m4a", "content_type": "audio/mp4", "url": "https://cdn.discordapp.com/v.m4a"}])
    assert m4a["opus"] is False and m4a["wave"] == ""
    assert message_voice([{"filename": "a.png", "content_type": "image/png", "url": "https://cdn.discordapp.com/a"}]) is None
