"""Discord QR-code login ("remote auth"), the same flow discord.com/login shows.

The relay plays the desktop side: it opens Discord's remote-auth gateway, gets a
fingerprint, and renders https://discord.com/ra/<fingerprint> as a QR code for the
N8 to display. You scan it with the Discord app on another phone and approve; the
relay receives a ticket, trades it for your token, and the token never leaves the
relay (it never travels to the N8).

Protocol: undocumented by Discord. Implemented from the community "Userdoccers" docs
(https://docs.discord.food/remote-authentication/desktop), gateway v2:
  hello -> init(encoded_public_key) -> nonce_proof(encrypted_nonce) -> nonce_proof(nonce)
  -> pending_remote_init(fingerprint) -> [QR shown] -> pending_ticket(encrypted_user_payload)
  -> pending_login(ticket) | cancel
RSA-2048, OAEP with SHA-256. Discord can change any of this without notice.
"""

from __future__ import annotations

import asyncio
import base64
import hashlib
import io
import json
import logging
import time
from dataclasses import dataclass, field
from typing import Awaitable, Callable

import aiohttp
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding, rsa

log = logging.getLogger("symrelay.login")

GATEWAY = "wss://remote-auth-gateway.discord.gg/?v=2"
TICKET_URL = "https://discord.com/api/v9/users/@me/remote-auth/login"
ORIGIN = "https://discord.com"  # the gateway rejects any other Origin
QR_PREFIX = "https://discord.com/ra/"

_OAEP = padding.OAEP(mgf=padding.MGF1(algorithm=hashes.SHA256()), algorithm=hashes.SHA256(), label=None)


# ---------------------------------------------------------------------- crypto helpers
def new_key() -> rsa.RSAPrivateKey:
    return rsa.generate_private_key(public_exponent=65537, key_size=2048)


def spki_der(key: rsa.RSAPrivateKey) -> bytes:
    return key.public_key().public_bytes(
        serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo
    )


def encoded_public_key(key: rsa.RSAPrivateKey) -> str:
    return base64.b64encode(spki_der(key)).decode("ascii")


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).decode("ascii").rstrip("=")


def fingerprint(key: rsa.RSAPrivateKey) -> str:
    """What Discord should echo back in pending_remote_init: SHA-256 of our public key."""
    return b64url(hashlib.sha256(spki_der(key)).digest())


def decrypt(key: rsa.RSAPrivateKey, b64: str) -> bytes:
    return key.decrypt(base64.b64decode(b64), _OAEP)


def nonce_proof(key: rsa.RSAPrivateKey, encrypted_nonce: str) -> str:
    return b64url(decrypt(key, encrypted_nonce))


def parse_user(payload: bytes) -> dict:
    """'id:discriminator:avatar:username'. Usernames can't contain ':' today, but split
    from the left a fixed number of times so one would still survive."""
    uid, disc, avatar, name = payload.decode("utf-8").split(":", 3)
    return {"id": uid, "name": name, "discriminator": disc, "avatar": None if avatar == "0" else avatar}


def qr_png(text: str, box: int = 7) -> bytes:
    """Black-on-white QR (scanners want light quiet zones). A real code (41 modules) is
    287 px at box=7: fits the 300 px card on the 360 px-wide N8 screen, shown 1:1."""
    import qrcode

    qr = qrcode.QRCode(border=2, box_size=box, error_correction=qrcode.constants.ERROR_CORRECT_M)
    qr.add_data(text)
    qr.make(fit=True)
    buf = io.BytesIO()
    qr.make_image(fill_color="black", back_color="white").save(buf, format="PNG")
    return buf.getvalue()


# ---------------------------------------------------------------------- the session
@dataclass
class LoginState:
    state: str = "idle"          # idle | starting | qr | scanned | done | expired | cancelled | failed
    url: str = ""                # what the QR encodes (only while state == "qr")
    user: dict | None = None     # who scanned it (after "scanned")
    error: str = ""
    expires_at: float = 0.0
    serial: int = 0              # bumps whenever the QR changes, for the phone's image cache
    _png: bytes = field(default=b"", repr=False)

    def public(self) -> dict:
        out = {"state": self.state, "serial": self.serial}
        if self.user:
            out["user"] = self.user["name"]
        if self.error:
            out["error"] = self.error
        if self.state == "qr":
            out["expires_in"] = max(0, int(self.expires_at - time.time()))
        return out


TokenSink = Callable[[str], Awaitable[None]]
TicketExchanger = Callable[[str], Awaitable[str]]


async def exchange_ticket(ticket: str) -> str:
    """POST the ticket; returns encrypted_token (base64). Uses curl_cffi's browser TLS
    fingerprint when available (discord.py-self depends on it), plain aiohttp otherwise."""
    headers = {"Origin": ORIGIN, "Referer": ORIGIN + "/login", "Content-Type": "application/json"}
    body = json.dumps({"ticket": ticket})
    try:
        from curl_cffi.requests import AsyncSession

        async with AsyncSession(impersonate="chrome") as s:
            r = await s.post(TICKET_URL, data=body, headers=headers, timeout=20)
            status, data = r.status_code, r.json()
    except ImportError:
        async with aiohttp.ClientSession() as s:
            async with s.post(TICKET_URL, data=body, headers=headers, timeout=aiohttp.ClientTimeout(total=20)) as r:
                status, data = r.status, await r.json(content_type=None)
    if status != 200 or "encrypted_token" not in data:
        if isinstance(data, dict) and data.get("captcha_key"):
            raise LoginError("captcha", "Discord asked for a captcha. Use the token fallback on the server.")
        raise LoginError("ticket_rejected", "Discord refused the login (HTTP " + str(status) + ").")
    return data["encrypted_token"]


class LoginError(Exception):
    def __init__(self, code: str, detail: str):
        super().__init__(detail)
        self.code, self.detail = code, detail


class RemoteAuth:
    """One QR login attempt at a time. start() is idempotent while one is running."""

    def __init__(self, on_token: TokenSink, exchanger: TicketExchanger = exchange_ticket,
                 gateway: str = GATEWAY):
        self.on_token = on_token
        self.exchanger = exchanger
        self.gateway = gateway
        self.status = LoginState()
        self._task: asyncio.Task | None = None

    @property
    def running(self) -> bool:
        return self._task is not None and not self._task.done()

    def start(self) -> None:
        if self.running:
            return
        self.status = LoginState(state="starting", serial=self.status.serial + 1)
        self._task = asyncio.get_running_loop().create_task(self._run())

    async def stop(self) -> None:
        # A successful login signs in from *inside* this task: never cancel/await ourselves.
        if self.running and asyncio.current_task() is not self._task:
            self._task.cancel()
            try:
                await self._task
            except (asyncio.CancelledError, Exception):
                pass

    def png(self) -> bytes:
        if self.status.state != "qr":
            return b""
        if not self.status._png:
            self.status._png = qr_png(self.status.url)
        return self.status._png

    def _set(self, **kw) -> None:
        for k, v in kw.items():
            setattr(self.status, k, v)
        log.info("QR login: %s", self.status.state)

    async def _run(self) -> None:
        key = new_key()
        beat: asyncio.Task | None = None
        try:
            async with aiohttp.ClientSession() as http:
                async with http.ws_connect(self.gateway, origin=ORIGIN, heartbeat=None,
                                           timeout=aiohttp.ClientWSTimeout(ws_close=10)) as ws:
                    async for frame in ws:
                        if frame.type != aiohttp.WSMsgType.TEXT:
                            break
                        msg = json.loads(frame.data)
                        op = msg.get("op")
                        if op == "hello":
                            self.status.expires_at = time.time() + msg.get("timeout_ms", 120000) / 1000
                            beat = asyncio.create_task(_heartbeat(ws, msg.get("heartbeat_interval", 41250)))
                            await ws.send_str(json.dumps({"op": "init", "encoded_public_key": encoded_public_key(key)}))
                        elif op == "nonce_proof":
                            await ws.send_str(json.dumps({"op": "nonce_proof",
                                                          "nonce": nonce_proof(key, msg["encrypted_nonce"])}))
                        elif op == "pending_remote_init":
                            if msg.get("fingerprint") != fingerprint(key):
                                raise LoginError("handshake", "Discord echoed a different key; try again.")
                            self._set(state="qr", url=QR_PREFIX + msg["fingerprint"], _png=b"")
                        elif op == "pending_ticket":
                            self._set(state="scanned", url="", _png=b"",
                                      user=parse_user(decrypt(key, msg["encrypted_user_payload"])))
                        elif op == "pending_login":
                            token = decrypt(key, await self.exchanger(msg["ticket"])).decode("utf-8")
                            await self.on_token(token)
                            self._set(state="done")
                            return
                        elif op == "cancel":
                            self._set(state="cancelled", url="", _png=b"")
                            return
                    # Socket closed without a result: Discord's session timer ran out (4003)
                    # or it dropped us. Either way the code on screen is dead.
                    code = ws.close_code
                    if self.status.state in ("qr", "starting", "scanned"):
                        self._set(state="expired", url="", _png=b"",
                                  error="" if code in (1000, 4003, None) else "closed " + str(code))
        except asyncio.CancelledError:
            raise
        except LoginError as e:
            self._set(state="failed", error=e.detail, url="", _png=b"")
        except Exception as e:  # network trouble, protocol change
            log.exception("QR login failed")
            self._set(state="failed", error="Couldn't reach Discord's login service (" + type(e).__name__ + ").",
                      url="", _png=b"")
        finally:
            if beat:
                beat.cancel()


async def _heartbeat(ws, interval_ms: int) -> None:
    while True:
        await asyncio.sleep(interval_ms / 1000 * 0.9)
        await ws.send_str('{"op":"heartbeat"}')
