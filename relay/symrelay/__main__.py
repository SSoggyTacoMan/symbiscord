"""Entry point: python -m symrelay [--demo] [--port N] [--env PATH] [--set-token | --sign-out]"""

from __future__ import annotations

import argparse
import asyncio
import getpass
import logging
import socket
import sys
from pathlib import Path

from aiohttp import web

from . import __version__
from .api import make_app
from .config import Config
from .core import Relay
from .media import MediaCache
from .store import Store

log = logging.getLogger("symrelay")


def lan_ip() -> str:
    """Best guess at the address the phone should use (no packets are sent)."""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("192.0.2.1", 9))  # TEST-NET address: just picks the outbound interface
        return s.getsockname()[0]
    except OSError:
        return "127.0.0.1"
    finally:
        s.close()


async def run(cfg: Config) -> None:
    account = None
    if cfg.demo:
        from .demo import DemoBackend

        backend = DemoBackend()
        store = Store(":memory:")
    else:
        from .account import LoggedOut

        if len(cfg.relay_key) < 16:
            # The relay acts as your Discord account: no key = anyone who finds it is you.
            sys.exit("RELAY_KEY must be set to 16+ characters in .env "
                     "(python3 -c \"import secrets; print(secrets.token_urlsafe(24))\").")

        backend = LoggedOut()
        store = Store(cfg.db_path)
    relay = Relay(cfg, store, backend)
    if not cfg.demo:
        from .account import Account
        from .discord_bridge import Bridge

        account = relay.account = Account(relay, cfg.token_file, lambda t: Bridge(t, cfg.guild_allowlist))
    media = MediaCache(cfg.media_cache)
    app = make_app(relay, media)
    runner = web.AppRunner(app, access_log=None)
    await runner.setup()
    site = web.TCPSite(runner, cfg.host, cfg.port)
    await site.start()
    if account:
        await account.start(cfg.discord_token)
    else:
        await backend.start(relay)

    log.info("symrelay %s%s listening on %s:%d", __version__, " (DEMO)" if cfg.demo else "", cfg.host, cfg.port)
    log.info("phone setup: relay address http://%s:%d  key: %s", lan_ip(), cfg.port,
             "(set)" if cfg.relay_key else "(none; set RELAY_KEY!)")
    try:
        await asyncio.Event().wait()
    finally:
        await relay.backend.stop()
        await runner.cleanup()
        store.close()


def main() -> None:
    ap = argparse.ArgumentParser(prog="symrelay", description="Discord relay for Symbian phones")
    ap.add_argument("--demo", action="store_true", help="fake Discord with chatty test users; no token needed")
    ap.add_argument("--port", type=int, help="override RELAY_PORT")
    ap.add_argument("--env", type=Path, default=Path(".env"), help="env file to load (default .env)")
    ap.add_argument("--set-token", action="store_true",
                    help="paste your Discord token at a hidden prompt (fallback when QR sign-in fails)")
    ap.add_argument("--sign-out", action="store_true", help="delete the stored token")
    ap.add_argument("-v", "--verbose", action="store_true")
    args = ap.parse_args()

    logging.basicConfig(
        level=logging.DEBUG if args.verbose else logging.INFO,
        format="%(asctime)s %(levelname)-5s %(name)s: %(message)s",
        datefmt="%H:%M:%S",
    )
    logging.getLogger("discord").setLevel(logging.WARNING if not args.verbose else logging.INFO)

    cfg = Config.from_env(args.env)
    cfg.demo = args.demo
    if args.set_token or args.sign_out:
        from .account import forget_token, looks_like_token, write_token

        if args.sign_out:
            forget_token(cfg.token_file)
            print("Token removed from", cfg.token_file, "- restart the relay.")
            return
        token = getpass.getpass("Discord token (input hidden): ").strip()
        if not looks_like_token(token):
            sys.exit("That doesn't look like a Discord token; nothing saved.")
        write_token(cfg.token_file, token)
        print("Saved to", cfg.token_file, "(owner-only). Restart the relay: sudo systemctl restart symbiscord")
        return
    if args.port:
        cfg.port = args.port
    try:
        asyncio.run(run(cfg))
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
