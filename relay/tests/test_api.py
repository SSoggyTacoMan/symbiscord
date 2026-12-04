import asyncio
import io

import pytest
from PIL import Image

from symrelay.api import make_app
from symrelay.config import Config
from symrelay.core import Relay
from symrelay.demo import ME_ID, DemoBackend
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
