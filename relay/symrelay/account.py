"""Which Discord account the relay is signed in as, and how it gets signed in.

Symbiscord signs in as YOUR OWN Discord account (like Discord-WearOS), which Discord
calls a "self-bot" and forbids: the account can be terminated. The owner chose that.

The token is the whole account. It lives only here, in a 0600 file on the relay
(RELAY_TOKEN_FILE), never in the phone and never in git. Ways in:
  * QR code: the phone shows the relay's QR, you scan it with the Discord app (remote_auth.py).
  * Typed or pasted on the phone (or the phone's pairing page): POST /login/token. The
    token crosses the relay key-protected API once, is checked with Discord, and is
    then stored here only; the phone keeps no copy.
  * On the server: `symrelay --set-token` (hidden prompt).
"""

from __future__ import annotations

import asyncio
import logging
import os
from pathlib import Path
from typing import Callable

import aiohttp

from .core import BackendError, Relay
from .remote_auth import RemoteAuth

log = logging.getLogger("symrelay.account")


def read_token(path: Path) -> str:
    try:
        return path.read_text(encoding="utf-8").strip()
    except FileNotFoundError:
        return ""


def write_token(path: Path, token: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    # Create with 0600 from the start: never a moment where the token is world-readable.
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(token.strip() + "\n")
    os.replace(tmp, path)


def forget_token(path: Path) -> None:
    try:
        path.unlink()
    except FileNotFoundError:
        pass


def looks_like_token(token: str) -> bool:
    """User tokens are three dot-separated base64url parts. Catches paste accidents only."""
    parts = token.strip().split(".")
    return len(parts) == 3 and all(parts) and len(token.strip()) >= 50 and " " not in token.strip()


async def check_with_discord(token: str) -> bool:
    """Ask Discord who the token belongs to. True = valid, False = Discord refused it.
    Raises BackendError when Discord can't be asked (network, outage)."""
    try:
        async with aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=15)) as s:
            async with s.get("https://discord.com/api/v9/users/@me",
                             headers={"Authorization": token, "User-Agent": "Mozilla/5.0"}) as r:
                if r.status in (401, 403):
                    return False
                if r.status != 200:
                    raise BackendError(502, "discord_error", "Discord answered " + str(r.status) + ". Try again.")
                return True
    except (aiohttp.ClientError, asyncio.TimeoutError):
        raise BackendError(502, "discord_unreachable", "The relay can't reach Discord right now.")


class LoggedOut:
    """Backend stand-in while nobody is signed in: an empty Discord."""

    ready = False

    async def start(self, relay) -> None: ...
    async def stop(self) -> None: ...
    def me(self) -> dict: return {"id": None, "name": "(signed out)", "avatar": None}
    def guilds(self) -> list[dict]: return []
    def channels(self, guild_id: int) -> list[dict]: return []
    def channel_info(self, channel_id: int): return None
    def bot_role_ids(self, guild_id: int) -> set[int]: return set()
    async def history(self, *a, **k): return []
    async def gifs(self, *a, **k): return []
    async def send(self, *a, **k): raise RuntimeError("signed out")
    async def typing(self, *a, **k): ...


BackendFactory = Callable[[str], object]  # token -> backend


class Account:
    def __init__(self, relay: Relay, token_file: Path, make_backend: BackendFactory):
        self.relay = relay
        self.token_file = token_file
        self.make_backend = make_backend
        self.qr = RemoteAuth(self.sign_in)
        self.check_token = check_with_discord   # tests swap in a fake Discord

    @property
    def signed_in(self) -> bool:
        return not isinstance(self.relay.backend, LoggedOut)

    async def start(self, env_token: str = "") -> None:
        token = read_token(self.token_file) or env_token
        if token:
            await self._switch(token)
        else:
            log.info("not signed in: open the app and scan the QR code, or run `symrelay --set-token`")

    async def sign_in(self, token: str) -> None:
        write_token(self.token_file, token)
        await self._switch(token)

    async def sign_in_with_token(self, token: str) -> None:
        """A token typed on the phone. Checked with Discord first, so a typo is a clear
        error on the phone instead of a sign-in that dies a moment later."""
        token = (token or "").strip()
        if not looks_like_token(token):
            raise BackendError(400, "bad_token", "That doesn't look like a Discord token.")
        if not await self.check_token(token):
            raise BackendError(400, "token_refused", "Discord refused that token. Copy it again.")
        await self.sign_in(token)

    async def sign_out(self) -> None:
        forget_token(self.token_file)
        await self.qr.stop()
        await self._swap(LoggedOut())
        self.relay.store.reset()  # the next account must not see this one's cache
        log.info("signed out; token file removed")

    def bridge_failed(self, reason: str, backend=None) -> None:
        """Discord rejected the token: discord.py-self raises LoginFailure only when
        GET /users/@me answers HTTP 401 (changed password, "log out all devices", ban).
        Such a token is dead, so it is deleted rather than kept around.

        A failure from a bridge that is no longer the current one (a late 401 from
        before a newer sign-in) is ignored. The check runs again inside the task,
        right before signing out, so a sign-in that lands in between is never undone."""
        import asyncio

        asyncio.get_running_loop().create_task(self._fail(reason, backend))

    async def _fail(self, reason: str, backend) -> None:
        if backend is not None and backend is not self.relay.backend:
            log.info("ignoring a failure from a replaced Discord session (%s)", reason)
            return
        log.warning("Discord session ended (%s); signing out and deleting the token", reason)
        await self.sign_out()

    def status(self) -> dict:
        me = self.relay.backend.me()
        return {
            "signed_in": self.signed_in,
            "ready": bool(self.relay.backend.ready),
            "user": me.get("name") if self.signed_in else None,
            "qr": self.qr.status.public(),
        }

    async def _switch(self, token: str) -> None:
        await self.qr.stop()
        backend = self.make_backend(token)
        if hasattr(backend, "on_fatal"):
            backend.on_fatal = lambda reason, b=backend: self.bridge_failed(reason, b)
        await self._swap(backend)

    async def _swap(self, backend) -> None:
        old = self.relay.backend
        self.relay.backend = backend
        self.relay.reset_session()
        try:
            await old.stop()
        except Exception:
            log.exception("stopping the previous backend failed")
        await backend.start(self.relay)
        self.relay.set_ready(bool(backend.ready))
        self.relay.tree_changed()  # phones re-bootstrap and learn the new state
