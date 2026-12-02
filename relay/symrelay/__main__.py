"""Entry point: python -m symrelay [--demo] [--port N] [--env PATH]"""

from __future__ import annotations

import argparse
import asyncio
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
    if cfg.demo:
        from .demo import DemoBackend

        backend = DemoBackend()
        store = Store(":memory:")
    else:
        if not cfg.discord_token:
            sys.exit("DISCORD_TOKEN is not set. Put it in relay/.env (see .env.example) or run with --demo.")
        from .discord_bridge import Bridge

        backend = Bridge(cfg.discord_token, cfg.guild_allowlist)
        store = Store(cfg.db_path)

    relay = Relay(cfg, store, backend)
    media = MediaCache(cfg.media_cache)
    app = make_app(relay, media)
    runner = web.AppRunner(app, access_log=None)
    await runner.setup()
    site = web.TCPSite(runner, cfg.host, cfg.port)
    await site.start()
    await backend.start(relay)

    log.info("symrelay %s%s listening on %s:%d", __version__, " (DEMO)" if cfg.demo else "", cfg.host, cfg.port)
    log.info("phone setup: relay address http://%s:%d  key: %s", lan_ip(), cfg.port,
             "(set)" if cfg.relay_key else "(none; set RELAY_KEY!)")
    try:
        await asyncio.Event().wait()
    finally:
        await backend.stop()
        await runner.cleanup()
        store.close()


def main() -> None:
    ap = argparse.ArgumentParser(prog="symrelay", description="Discord relay for Symbian phones")
    ap.add_argument("--demo", action="store_true", help="fake Discord with chatty test users; no token needed")
    ap.add_argument("--port", type=int, help="override RELAY_PORT")
    ap.add_argument("--env", type=Path, default=Path(".env"), help="env file to load (default .env)")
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
    if args.port:
        cfg.port = args.port
    try:
        asyncio.run(run(cfg))
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
