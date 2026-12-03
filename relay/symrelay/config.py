"""Relay configuration: environment variables, optionally loaded from a .env file.

No python-dotenv dependency: the format is plain KEY=VALUE lines, # comments allowed.
"""

from __future__ import annotations

import os
from dataclasses import dataclass, field
from pathlib import Path


def load_dotenv(path: Path) -> None:
    """Load KEY=VALUE lines into os.environ without overriding real env vars."""
    if not path.is_file():
        return
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        value = value.strip().strip('"').strip("'")
        os.environ.setdefault(key.strip(), value)


def _csv(name: str) -> list[str]:
    return [p.strip() for p in os.environ.get(name, "").split(",") if p.strip()]


def _ids(name: str) -> set[int]:
    out = set()
    for p in _csv(name):
        if p.isdigit():
            out.add(int(p))
    return out


@dataclass
class Config:
    discord_token: str = ""          # optional; the token file (QR / --set-token) is preferred
    token_file: Path = Path("account.token")
    relay_key: str = ""
    host: str = "0.0.0.0"
    port: int = 8080
    db_path: Path = Path("relay.db")
    media_cache: Path = Path("media-cache")
    # Highlight rules (see highlight.py)
    highlight_user_ids: set[int] = field(default_factory=set)
    highlight_words: list[str] = field(default_factory=list)
    # Optional: only expose these servers to the phone (empty = all of yours)
    guild_allowlist: set[int] = field(default_factory=set)
    # Send limiter: burst of N, refilling one token every `send_interval` seconds
    send_burst: int = 4
    send_interval: float = 1.5
    demo: bool = False

    @classmethod
    def from_env(cls, env_file: Path | None = Path(".env")) -> "Config":
        if env_file is not None:
            load_dotenv(env_file)
        e = os.environ.get
        return cls(
            discord_token=e("DISCORD_TOKEN", ""),
            token_file=Path(e("RELAY_TOKEN_FILE", "account.token")),
            relay_key=e("RELAY_KEY", ""),
            host=e("RELAY_HOST", "0.0.0.0"),
            port=int(e("RELAY_PORT", "8080")),
            db_path=Path(e("RELAY_DB", "relay.db")),
            media_cache=Path(e("RELAY_MEDIA_CACHE", "media-cache")),
            highlight_user_ids=_ids("HIGHLIGHT_USER_IDS"),
            highlight_words=[w.lower() for w in _csv("HIGHLIGHT_WORDS")],
            guild_allowlist=_ids("GUILD_ALLOWLIST"),
            send_burst=int(e("SEND_BURST", "4")),
            send_interval=float(e("SEND_INTERVAL", "1.5")),
        )
