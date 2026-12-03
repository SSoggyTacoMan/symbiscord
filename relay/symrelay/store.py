"""SQLite message cache + per-channel read markers.

Single-user, single-process: plain synchronous sqlite3 is plenty fast (sub-ms
queries on the indexed (channel_id, id) pair) and keeps the code obvious.
Message IDs are Discord snowflakes stored as INTEGER so ordering is numeric.
"""

from __future__ import annotations

import json
import sqlite3
from pathlib import Path

SCHEMA = """
CREATE TABLE IF NOT EXISTS messages (
    id          INTEGER PRIMARY KEY,
    channel_id  INTEGER NOT NULL,
    author_id   INTEGER NOT NULL,
    mine        INTEGER NOT NULL DEFAULT 0,
    highlight   INTEGER NOT NULL DEFAULT 0,
    deleted     INTEGER NOT NULL DEFAULT 0,
    data        TEXT    NOT NULL
);
CREATE INDEX IF NOT EXISTS messages_by_channel ON messages(channel_id, id);
CREATE TABLE IF NOT EXISTS read_state (
    channel_id    INTEGER PRIMARY KEY,
    last_read_id  INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS kv (
    k TEXT PRIMARY KEY,
    v TEXT NOT NULL
);
"""

# Keep the cache bounded: this many newest messages per channel survive pruning.
KEEP_PER_CHANNEL = 500


class Store:
    def __init__(self, path: Path | str):
        self.db = sqlite3.connect(str(path))
        self.db.execute("PRAGMA journal_mode=WAL")
        self.db.execute("PRAGMA synchronous=NORMAL")
        self.db.executescript(SCHEMA)
        self.db.commit()

    def close(self) -> None:
        self.db.close()

    def reset(self) -> None:
        """Forget everything (another account signed in): messages, read markers, kv."""
        self.db.executescript("DELETE FROM messages; DELETE FROM read_state; DELETE FROM kv;")
        self.db.commit()

    # ---- messages -------------------------------------------------------
    def put(self, msg: dict) -> None:
        """Insert or replace a rendered message dict (see render.py)."""
        self.db.execute(
            "INSERT OR REPLACE INTO messages(id, channel_id, author_id, mine, highlight, deleted, data)"
            " VALUES (?, ?, ?, ?, ?, 0, ?)",
            (
                int(msg["id"]),
                int(msg["channel"]),
                int(msg["author"]["id"]),
                1 if msg.get("mine") else 0,
                1 if msg.get("highlight") else 0,
                json.dumps(msg, separators=(",", ":")),
            ),
        )
        self.db.commit()

    def put_many(self, msgs: list[dict]) -> None:
        for m in msgs:
            self.put(m)

    def get(self, message_id: int) -> dict | None:
        row = self.db.execute(
            "SELECT data FROM messages WHERE id=? AND deleted=0", (message_id,)
        ).fetchone()
        return json.loads(row[0]) if row else None

    def mark_deleted(self, message_id: int) -> None:
        self.db.execute("UPDATE messages SET deleted=1 WHERE id=?", (message_id,))
        self.db.commit()

    def latest(self, channel_id: int, limit: int) -> list[dict]:
        rows = self.db.execute(
            "SELECT data FROM messages WHERE channel_id=? AND deleted=0 ORDER BY id DESC LIMIT ?",
            (channel_id, limit),
        ).fetchall()
        return [json.loads(r[0]) for r in reversed(rows)]

    def after(self, channel_id: int, after_id: int, limit: int) -> list[dict]:
        rows = self.db.execute(
            "SELECT data FROM messages WHERE channel_id=? AND deleted=0 AND id>? ORDER BY id ASC LIMIT ?",
            (channel_id, after_id, limit),
        ).fetchall()
        return [json.loads(r[0]) for r in rows]

    def before(self, channel_id: int, before_id: int, limit: int) -> list[dict]:
        rows = self.db.execute(
            "SELECT data FROM messages WHERE channel_id=? AND deleted=0 AND id<? ORDER BY id DESC LIMIT ?",
            (channel_id, before_id, limit),
        ).fetchall()
        return [json.loads(r[0]) for r in reversed(rows)]

    def newest_id(self, channel_id: int) -> int:
        row = self.db.execute(
            "SELECT MAX(id) FROM messages WHERE channel_id=? AND deleted=0", (channel_id,)
        ).fetchone()
        return row[0] or 0

    def recent_authors(self, channel_id: int, limit: int = 200) -> dict[str, int]:
        """Display name (lowercased) -> author id, for turning '@Name' into a real mention."""
        rows = self.db.execute(
            "SELECT author_id, data FROM messages WHERE channel_id=? ORDER BY id DESC LIMIT ?",
            (channel_id, limit),
        ).fetchall()
        out: dict[str, int] = {}
        for author_id, data in rows:
            name = json.loads(data)["author"]["name"].lower()
            out.setdefault(name, author_id)
        return out

    def prune(self, channel_id: int) -> None:
        self.db.execute(
            "DELETE FROM messages WHERE channel_id=? AND id < ("
            " SELECT COALESCE(MIN(id), 0) FROM ("
            "  SELECT id FROM messages WHERE channel_id=? ORDER BY id DESC LIMIT ?))",
            (channel_id, channel_id, KEEP_PER_CHANNEL),
        )
        self.db.commit()

    # ---- read state -----------------------------------------------------
    def last_read(self, channel_id: int) -> int | None:
        row = self.db.execute(
            "SELECT last_read_id FROM read_state WHERE channel_id=?", (channel_id,)
        ).fetchone()
        return row[0] if row else None

    def set_last_read(self, channel_id: int, message_id: int) -> None:
        cur = self.last_read(channel_id) or 0
        if message_id <= cur:
            return
        self.db.execute(
            "INSERT OR REPLACE INTO read_state(channel_id, last_read_id) VALUES (?, ?)",
            (channel_id, message_id),
        )
        self.db.commit()

    def counts_since(self, channel_id: int, since_id: int) -> tuple[int, int]:
        """(unread, mentions) among cached messages newer than since_id, excluding our own."""
        row = self.db.execute(
            "SELECT COUNT(*), COALESCE(SUM(highlight), 0) FROM messages"
            " WHERE channel_id=? AND id>? AND deleted=0 AND mine=0",
            (channel_id, since_id),
        ).fetchone()
        return int(row[0]), int(row[1])

    # ---- kv -------------------------------------------------------------
    def kv_get(self, key: str, default: str | None = None) -> str | None:
        row = self.db.execute("SELECT v FROM kv WHERE k=?", (key,)).fetchone()
        return row[0] if row else default

    def kv_set(self, key: str, value: str) -> None:
        self.db.execute("INSERT OR REPLACE INTO kv(k, v) VALUES (?, ?)", (key, value))
        self.db.commit()
