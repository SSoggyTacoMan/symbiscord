"""Sign-in: QR remote auth (against a fake Discord gateway), token storage, sign-out,
DMs, and read state shared with Discord's other clients."""

import asyncio
import base64
import json
import os
import stat

import pytest
from aiohttp import WSMsgType, web
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding

from symrelay import remote_auth as ra
from symrelay.account import Account, LoggedOut, looks_like_token, read_token
from symrelay.api import make_app
from symrelay.config import Config
from symrelay.core import Relay
from symrelay.demo import DemoBackend
from symrelay.media import MediaCache
from symrelay.store import Store

KEY = "sekrit"
H = {"X-Relay-Key": KEY}
# Token-shaped but obviously fake (and not in the form secret scanners look for).
TOKEN = ".".join(["x" * 24, "y" * 6, "z" * 38])
OAEP = padding.OAEP(mgf=padding.MGF1(algorithm=hashes.SHA256()), algorithm=hashes.SHA256(), label=None)


def enc(pub, data: bytes) -> str:
    return base64.b64encode(pub.encrypt(data, OAEP)).decode()


# ---------------------------------------------------------------------- crypto pieces
def test_nonce_proof_and_fingerprint_follow_the_protocol():
    key = ra.new_key()
    nonce = os.urandom(32)
    proof = ra.nonce_proof(key, enc(key.public_key(), nonce))
    assert proof == base64.urlsafe_b64encode(nonce).decode().rstrip("=") and "=" not in proof
    spki = serialization.load_der_public_key(base64.b64decode(ra.encoded_public_key(key)))
    assert spki.public_numbers() == key.public_key().public_numbers()
    assert len(ra.fingerprint(key)) == 43  # unpadded base64url of a SHA-256


def test_user_payload_and_qr_image():
    u = ra.parse_user(b"852892297661906993:0:0:dolfies")
    assert u == {"id": "852892297661906993", "name": "dolfies", "discriminator": "0", "avatar": None}
    assert ra.qr_png("https://discord.com/ra/abc").startswith(b"\x89PNG")


def test_token_sanity_check():
    assert looks_like_token(TOKEN)
    assert not looks_like_token("hello") and not looks_like_token("a.b.c")


# ---------------------------------------------------------------------- fake Discord gateway
def fake_gateway(script: str):
    """A remote-auth gateway speaking v2. script: 'login' | 'cancel'."""
    seen = {}

    async def ws_handler(request):
        seen["origin"] = request.headers.get("Origin")
        ws = web.WebSocketResponse()
        await ws.prepare(request)
        await ws.send_json({"op": "hello", "heartbeat_interval": 41250, "timeout_ms": 120000})
        init = json.loads((await ws.receive()).data)
        pub = serialization.load_der_public_key(base64.b64decode(init["encoded_public_key"]))
        nonce = os.urandom(32)
        await ws.send_json({"op": "nonce_proof", "encrypted_nonce": enc(pub, nonce)})
        proof = json.loads((await ws.receive()).data)
        assert proof["op"] == "nonce_proof"
        assert proof["nonce"] == base64.urlsafe_b64encode(nonce).decode().rstrip("=")
        der = pub.public_bytes(serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
        await ws.send_json({"op": "pending_remote_init", "fingerprint": ra.b64url(__import__("hashlib").sha256(der).digest())})
        await asyncio.sleep(0.05)  # "phone shows the QR, user scans"
        await ws.send_json({"op": "pending_ticket",
                            "encrypted_user_payload": enc(pub, b"42:0:0:maaren")})
        await asyncio.sleep(0.05)
        if script == "cancel":
            await ws.send_json({"op": "cancel"})
        else:
            seen["pub"] = pub
            await ws.send_json({"op": "pending_login", "ticket": "TICKET"})
        await ws.close()
        return ws

    return ws_handler, seen


async def test_qr_login_end_to_end(aiohttp_server, tmp_path):
    handler, seen = fake_gateway("login")
    app = web.Application()
    app.router.add_get("/", handler)
    server = await aiohttp_server(app)

    async def exchanger(ticket):
        assert ticket == "TICKET"
        return enc(seen["pub"], TOKEN.encode())

    got = []
    states = []

    async def on_token(t):
        got.append(t)

    auth = ra.RemoteAuth(on_token, exchanger=exchanger, gateway=str(server.make_url("/")).replace("http", "ws"))
    auth.start()
    for _ in range(200):
        states.append(auth.status.state)
        if auth.status.state == "qr":
            assert auth.png().startswith(b"\x89PNG")
            assert auth.status.url.startswith("https://discord.com/ra/")
        if not auth.running:
            break
        await asyncio.sleep(0.01)
    assert got == [TOKEN]
    assert seen["origin"] == "https://discord.com"
    assert "qr" in states and auth.status.state == "done"
    assert auth.status.user["name"] == "maaren"


async def test_qr_cancel_on_phone(aiohttp_server):
    handler, _ = fake_gateway("cancel")
    app = web.Application()
    app.router.add_get("/", handler)
    server = await aiohttp_server(app)

    async def never(_t):
        raise AssertionError("no token on cancel")

    auth = ra.RemoteAuth(never, gateway=str(server.make_url("/")).replace("http", "ws"))
    auth.start()
    while auth.running:
        await asyncio.sleep(0.01)
    assert auth.status.state == "cancelled" and auth.png() == b""


# ---------------------------------------------------------------------- the account
@pytest.fixture
async def signed_out(aiohttp_client, tmp_path):
    cfg = Config(relay_key=KEY, media_cache=tmp_path / "m")
    relay = Relay(cfg, Store(":memory:"), LoggedOut())
    made = []

    def factory(token):
        b = DemoBackend(autoplay=False, seed=2)
        made.append(token)
        return b

    acc = relay.account = Account(relay, tmp_path / "account.token", factory)
    client = await aiohttp_client(make_app(relay, MediaCache(cfg.media_cache)))
    await acc.start()
    return client, relay, acc, made


async def test_signed_out_relay_says_so(signed_out):
    client, relay, acc, made = signed_out
    body = await (await client.get("/bootstrap", headers=H)).json()
    assert body["signed_in"] is False and body["guilds"] == []
    st = await (await client.get("/login", headers=H)).json()
    assert st["signed_in"] is False and st["qr"]["state"] == "idle"
    assert (await client.get("/login/qr.png", headers=H)).status == 404
    assert (await client.get("/login", headers={})).status == 401  # sign-in is behind the relay key too


async def test_sign_in_stores_token_privately_then_sign_out_forgets(signed_out, tmp_path):
    client, relay, acc, made = signed_out
    await acc.sign_in(TOKEN)
    path = tmp_path / "account.token"
    assert made == [TOKEN] and read_token(path) == TOKEN
    assert stat.S_IMODE(path.stat().st_mode) == 0o600
    body = await (await client.get("/bootstrap", headers=H)).json()
    assert body["signed_in"] is True and any(g["id"] == "0" for g in body["guilds"])
    assert TOKEN not in json.dumps(body)  # the token never goes to the phone

    assert (await client.post("/logout", json={}, headers=H)).status == 400  # needs confirm
    r = await client.post("/logout", json={"confirm": "yes"}, headers=H)
    assert (await r.json())["signed_in"] is False and not path.exists()


async def test_state_changes_need_the_header_not_the_query(signed_out):
    client, relay, acc, made = signed_out
    await acc.sign_in(TOKEN)
    r = await client.post("/logout?key=" + KEY, json={"confirm": "yes"})
    assert r.status == 401 and acc.signed_in
    assert (await client.get("/login?key=" + KEY)).status == 200  # GETs may (QML Image)


async def test_rejected_token_is_deleted(signed_out, tmp_path):
    client, relay, acc, made = signed_out
    await acc.sign_in(TOKEN)
    acc.bridge_failed("Discord rejected the token", relay.backend)
    for _ in range(50):
        if not acc.signed_in:
            break
        await asyncio.sleep(0.01)
    assert not acc.signed_in
    assert not any(p.name.startswith("account.token") for p in tmp_path.iterdir())


async def test_stale_session_failure_cannot_sign_out_a_newer_one(signed_out, tmp_path):
    client, relay, acc, made = signed_out
    await acc.sign_in(TOKEN)
    old = relay.backend
    await acc.sign_in(TOKEN)          # e.g. re-scanned while the old session was dying
    acc.bridge_failed("late 401 from the old session", old)
    await asyncio.sleep(0.05)
    assert acc.signed_in and (tmp_path / "account.token").exists()


async def test_sign_in_between_failure_and_sign_out_wins(signed_out, tmp_path):
    """The failure is reported while the old bridge is current, but a new sign-in
    lands before the deferred sign-out runs: the new session must survive."""
    client, relay, acc, made = signed_out
    await acc.sign_in(TOKEN)
    acc.bridge_failed("401 from the current session", relay.backend)  # check would pass now
    await acc.sign_in(TOKEN)                                           # ...but this lands first
    await asyncio.sleep(0.05)
    assert acc.signed_in and (tmp_path / "account.token").exists()


async def test_qr_start_refused_when_signed_in(signed_out):
    client, relay, acc, made = signed_out
    await acc.sign_in(TOKEN)
    assert (await client.post("/login/qr", json={}, headers=H)).status == 409


async def test_relay_follows_reads_on_other_devices(signed_out):
    client, relay, acc, made = signed_out
    await acc.sign_in(TOKEN)
    backend = relay.backend
    dm = 940000000000000001
    backend._post(dm, backend._make(dm, 910000000000000001, "psst"))
    st = relay.unread_state(dm, backend._channels[dm]["last_message_id"])
    assert st["unread"] == 1 and st["mentions"] == 1  # a DM to you counts as a mention
    relay.read_elsewhere(dm, int(backend._history[dm][-1]["id"]))
    assert relay.unread_state(dm, backend._channels[dm]["last_message_id"])["unread"] == 0


def test_bridge_builds_without_connecting():
    from symrelay.discord_bridge import DM_GUILD, Bridge

    b = Bridge(TOKEN)
    assert DM_GUILD == 0 and b.ready is False and b.me()["id"] is None


async def test_qr_login_through_the_account(aiohttp_server, signed_out, monkeypatch):
    """The real path: the QR task's success hands the token to Account.sign_in."""
    client, relay, acc, made = signed_out
    handler, seen = fake_gateway("login")
    app = web.Application()
    app.router.add_get("/", handler)
    server = await aiohttp_server(app)

    async def exchanger(ticket):
        return enc(seen["pub"], TOKEN.encode())

    acc.qr.exchanger = exchanger
    acc.qr.gateway = str(server.make_url("/")).replace("http", "ws")
    r = await client.post("/login/qr", json={}, headers=H)
    assert r.status == 200
    for _ in range(300):
        if acc.signed_in:
            break
        await asyncio.sleep(0.01)
    assert acc.signed_in and made == [TOKEN]
    await asyncio.sleep(0.02)
    assert acc.qr.status.state == "done"


async def test_token_typed_on_the_phone(signed_out, tmp_path):
    """POST /login/token: checked with Discord, stored on the relay, never echoed back."""
    client, relay, acc, made = signed_out
    seen = []

    async def fake_discord(token):
        seen.append(token)
        return token == TOKEN

    acc.check_token = fake_discord
    r = await client.post("/login/token", json={"token": "hello"}, headers=H)
    assert r.status == 400 and (await r.json())["error"] == "bad_token" and seen == []
    other = TOKEN.replace("x", "q")
    r = await client.post("/login/token", json={"token": other}, headers=H)
    assert r.status == 400 and (await r.json())["error"] == "token_refused" and not acc.signed_in
    assert (await client.post("/login/token", json={"token": TOKEN})).status == 401  # needs the key
    r = await client.post("/login/token", json={"token": "  " + TOKEN + "\n"}, headers=H)
    body = await r.json()
    assert r.status == 200 and body["signed_in"] is True and TOKEN not in json.dumps(body)
    assert made == [TOKEN] and read_token(tmp_path / "account.token") == TOKEN
