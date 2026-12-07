"""The relay's brain: glues a Discord-ish backend to the cache, the event hub
and the send limiter. The HTTP layer (api.py) is a thin shell around this.

Backends (discord_bridge.Bridge, demo.DemoBackend) push incoming activity in
via the ingest_* methods and answer pull requests (history, send, typing).
"""

from __future__ import annotations

import asyncio
import logging
import re
import time
from typing import NamedTuple, Protocol

from .config import Config
from .highlight import HighlightInput, HighlightRules, is_highlight
from .hub import Hub
from .media import clean_photo
from .ratelimit import TokenBucket
from .render import EMOJI_KEY_RE, apply_reaction, emoji_choices, emojize, gif_result, snippet
from .store import Store

log = logging.getLogger("symrelay")

MAX_CONTENT = 2000
STATUSES = ("online", "idle", "dnd", "invisible")
MENTIONS_MAX = 50
DM_GUILD = 0  # the pseudo-server the backends file DMs under
NONCE_TTL = 600  # seconds a send nonce is remembered for retry de-duplication


def where(ch: dict, guild_names: dict[str, str]) -> str:
    """Where a message was posted, for lists that mix channels: "#general · Server",
    "@Alice" for a DM, the group's name for a group DM."""
    if ch.get("kind") == "dm":
        return "@" + ch["name"]
    if ch.get("kind") == "group":
        return ch["name"]
    guild = guild_names.get(ch.get("guild") or "")
    return "#" + ch["name"] + (" \u00b7 " + guild if guild else "")


class BackendError(Exception):
    def __init__(self, status: int, code: str, detail: str = ""):
        super().__init__(detail or code)
        self.status, self.code, self.detail = status, code, detail


class RateLimited(Exception):
    def __init__(self, retry_after: float):
        super().__init__("rate limited")
        self.retry_after = retry_after


class MentionsPage(NamedTuple):
    messages: list[dict]
    raw_count: int
    last_id: str


class Backend(Protocol):
    ready: bool

    async def start(self, relay: "Relay") -> None: ...
    async def stop(self) -> None: ...
    def me(self) -> dict: ...
    def guilds(self) -> list[dict]: ...
    def channels(self, guild_id: int) -> list[dict]: ...
    def channel_info(self, channel_id: int) -> dict | None: ...
    def bot_role_ids(self, guild_id: int) -> set[int]: ...
    async def history(
        self, channel_id: int, limit: int, before: int | None = None, after: int | None = None
    ) -> list[dict]: ...
    async def send(
        self, channel_id: int, content: str, nonce: str | None, reply_to: int | None
    ) -> dict: ...
    async def typing(self, channel_id: int) -> None: ...
    async def edit(self, channel_id: int, message_id: int, content: str) -> dict: ...
    async def delete(self, channel_id: int, message_id: int) -> None: ...
    async def react(self, channel_id: int, message_id: int, emoji: str, on: bool) -> None: ...
    async def forward(self, channel_id: int, message_id: int, to_channel: int, nonce: str | None) -> dict: ...
    async def send_photo(
        self, channel_id: int, content: str, nonce: str | None, reply_to: int | None, data: bytes, filename: str
    ) -> dict: ...
    async def set_status(self, status: str) -> None: ...
    async def mentions(self, before: int | None, limit: int) -> MentionsPage: ...
    async def pins(self, channel_id: int) -> list[dict]: ...
    async def emojis(self, guild_id: int) -> list[dict]: ...  # Discord's raw emoji objects
    async def gifs(self, query: str) -> list[dict]: ...  # Discord's raw GIF search entries
    async def send_voice(
        self, channel_id: int, nonce: str | None, reply_to: int | None, ogg: bytes, secs: float, waveform: str
    ) -> dict: ...


class Relay:
    def __init__(self, config: Config, store: Store, backend: Backend):
        self.config = config
        self.store = store
        self.backend = backend
        self.hub = Hub()
        self.bucket = TokenBucket(config.send_burst, config.send_interval)
        self.started_at = time.time()
        self._synced: set[int] = set()       # channels whose latest page we fetched this run
        self._floor: dict[int, int] = {}     # oldest id from which the cache is gap-free
        self._session_gen = 0
        self._sends: dict[str, tuple[float, asyncio.Future]] = {}
        self.account = None                  # account.Account, when sign-in is managed

    def reset_session(self) -> None:
        """The backend was swapped (sign-in/out): nothing fetched so far is trustworthy."""
        self._session_gen += 1
        self._synced.clear()
        self._floor.clear()
        self._sends.clear()

    def account_seen(self, user_id: str) -> None:
        """Called once the backend knows who it is. A different account than the one this
        cache belongs to (token replaced on the server) wipes the cache first."""
        if self.store.kv_get("account_id") not in (None, user_id):
            log.info("a different account signed in; clearing the message cache")
            self.store.reset()
            self.reset_session()
        self.store.kv_set("account_id", user_id)

    # ------------------------------------------------------------------ highlight
    def is_highlight(self, inp: HighlightInput, guild_id: int | None) -> bool:
        me = self.backend.me()
        rules = HighlightRules(
            bot_id=int(me["id"]) if me.get("id") else 0,
            user_ids=self.config.highlight_user_ids,
            words=self.config.highlight_words,
            bot_role_ids=self.backend.bot_role_ids(guild_id) if guild_id else set(),
        )
        try:
            return is_highlight(inp, rules)
        except Exception:  # a typo in the user-editable rule must not kill ingestion
            log.exception("is_highlight failed; treating message as normal")
            return False

    def replies_to_mine(self, message_id: int | None) -> bool:
        if not message_id:
            return False
        ref = self.store.get(message_id)
        return bool(ref and ref.get("mine"))

    # ------------------------------------------------------------------ ingest (push)
    def set_ready(self, ready: bool) -> None:
        self.hub.publish("status", ready=ready)

    def ingest(self, msg: dict) -> None:
        ch = int(msg["channel"])
        if self.store.last_read(ch) is None:
            # First sight of this channel is *this* message: Discord already bumped the
            # channel's last_message_id to it, so seed the marker just before it, or
            # the very message that woke us would count as read.
            self.store.set_last_read(ch, int(msg["id"]) - 1)
        self.store.put(msg)
        self.hub.publish("msg", channel=msg["channel"], message=msg)
        if msg.get("mine"):
            self.store.set_last_read(ch, int(msg["id"]))
        self._publish_unread(ch, ping=msg if msg.get("highlight") else None, activity=True)
        if int(msg["id"]) % 50 == 0:  # cheap, occasional
            self.store.prune(ch)

    def ingest_edit(self, msg: dict) -> None:
        self.store.put(msg)
        self.hub.publish("edit", channel=msg["channel"], message=msg)

    def ingest_delete(self, channel_id: int, message_id: int) -> None:
        self.store.mark_deleted(message_id)
        self.hub.publish("del", channel=str(channel_id), id=str(message_id))
        self._publish_unread(channel_id)

    def ingest_reaction(self, channel_id: int, message_id: int, entry: dict | None,
                        delta: int, mine: bool) -> None:
        """One user's reaction came or went. Only messages we hold are updated."""
        msg = self.store.get(message_id)
        if entry is None or msg is None or msg.get("channel") != str(channel_id):
            return
        msg["reactions"] = apply_reaction(msg.get("reactions"), entry, delta, mine)
        self.ingest_edit(msg)

    def ingest_reaction_clear(self, channel_id: int, message_id: int, key: str | None = None) -> None:
        """All reactions (key None) or every reaction with one emoji were removed."""
        msg = self.store.get(message_id)
        if msg is None or msg.get("channel") != str(channel_id):
            return
        msg["reactions"] = [r for r in msg.get("reactions") or [] if key is not None and r["key"] != key]
        self.ingest_edit(msg)

    def ingest_typing(self, channel_id: int, user_id: int, name: str) -> None:
        me = self.backend.me()
        if str(user_id) == str(me.get("id")):
            return
        self.hub.publish("typing", channel=str(channel_id), user=name, user_id=str(user_id))

    def tree_changed(self) -> None:
        """Guilds/channels were added, removed or renamed: the phone should re-bootstrap."""
        self.hub.publish("tree")

    # ------------------------------------------------------------------ unread
    def unread_state(self, channel_id: int, last_message_id: int | None, acked_id: int | None = None) -> dict:
        last_read = self.store.last_read(channel_id)
        if acked_id and (last_read is None or acked_id > last_read):
            # Read on another device (Discord's read state is ahead of ours): follow it.
            self.store.set_last_read(channel_id, acked_id)
            last_read = acked_id
        if last_read is None:
            # First time we see this channel: everything before now counts as read.
            start = max(last_message_id or 0, self.store.newest_id(channel_id))
            self.store.set_last_read(channel_id, start)
            last_read = start
        unread, mentions = self.store.counts_since(channel_id, last_read)
        has = unread > 0 or (last_message_id or 0) > last_read
        return {"unread": unread, "mentions": mentions, "has_unread": has}

    def _publish_unread(self, channel_id: int, ping: dict | None = None, activity: bool = False) -> None:
        info = self.backend.channel_info(channel_id) or {}
        state = self.unread_state(channel_id, info.get("last_message_id"), info.get("acked_id"))
        fields = {"channel": str(channel_id), "guild": info.get("guild"), **state}
        if activity and info.get("kind") in ("dm", "group"):
            fields["activity"] = True
        if ping:
            fields["ping"] = {
                "author": ping["author"]["name"],
                "text": snippet(ping["text"], 80),
                "channel_name": info.get("name", ""),
                "id": ping["id"],
            }
        self.hub.publish("unread", **fields)

    def mark_read(self, channel_id: int, message_id: int | None) -> dict:
        if message_id is None:
            info = self.backend.channel_info(channel_id) or {}
            message_id = max(info.get("last_message_id") or 0, self.store.newest_id(channel_id))
        self.store.set_last_read(channel_id, message_id)
        ack = getattr(self.backend, "ack", None)
        if ack and message_id:
            # Tell Discord too, so your other devices stop showing it as unread.
            task = asyncio.get_running_loop().create_task(ack(channel_id, message_id))
            task.add_done_callback(lambda t: t.cancelled() or (t.exception() and log.warning(
                "ack failed: %r", t.exception())))
        self._publish_unread(channel_id)
        info = self.backend.channel_info(channel_id) or {}
        return self.unread_state(channel_id, info.get("last_message_id"), info.get("acked_id"))

    def read_elsewhere(self, channel_id: int, message_id: int) -> None:
        """Discord says you read up to message_id on some device."""
        last = self.store.last_read(channel_id)
        if last is None or message_id > last:
            self.store.set_last_read(channel_id, message_id)
            self._publish_unread(channel_id)

    # ------------------------------------------------------------------ queries (pull)
    def guild_list(self) -> list[dict]:
        out = []
        for g in self.backend.guilds():
            unread = mentions = 0
            has = False
            for c in self.backend.channels(int(g["id"])):
                st = self.unread_state(int(c["id"]), c.get("last_message_id"), c.get("acked_id"))
                unread += st["unread"]
                mentions += st["mentions"]
                has = has or st["has_unread"]
            out.append({**g, "unread": unread, "mentions": mentions, "has_unread": has})
        return out

    def channel_list(self, guild_id: int) -> list[dict]:
        out = []
        for c in self.backend.channels(guild_id):
            st = self.unread_state(int(c["id"]), c.get("last_message_id"), c.get("acked_id"))
            c = {k: v for k, v in c.items() if k not in ("last_message_id", "acked_id")}
            out.append({**c, **st})
        return out

    def bootstrap(self) -> dict:
        guilds = []
        for g in self.guild_list():
            guilds.append({**g, "channels": self.channel_list(int(g["id"]))})
        return {
            "epoch": self.hub.epoch,
            "seq": self.hub.seq,
            "ready": self.backend.ready,
            "signed_in": self.account is None or self.account.signed_in,
            "me": self.backend.me(),
            "guilds": guilds,
        }

    async def messages(
        self, channel_id: int, after: int | None = None, before: int | None = None, limit: int = 50
    ) -> dict:
        if self.backend.channel_info(channel_id) is None:
            raise BackendError(404, "unknown_channel")
        limit = max(1, min(100, limit))

        if channel_id not in self._synced:
            page = await self.backend.history(channel_id, limit=50)
            self.store.put_many(page)
            self._synced.add(channel_id)
            self._floor[channel_id] = 0 if len(page) < 50 else int(page[0]["id"])

        floor = self._floor.get(channel_id, 0)

        if before is not None:
            local = self.store.before(channel_id, before, limit)
            if len(local) == limit and int(local[0]["id"]) >= floor:
                return {"messages": local, "more_before": True}
            page = await self.backend.history(channel_id, limit=limit, before=before)
            self.store.put_many(page)
            if before >= floor:
                self._floor[channel_id] = 0 if len(page) < limit else min(floor, int(page[0]["id"]))
            return {"messages": page, "more_before": len(page) == limit}

        if after is not None:
            if after < floor:
                # The phone is further behind than our gap-free cache: give it the latest page.
                return {"messages": self.store.latest(channel_id, limit), "gap": True}
            newer = self.store.after(channel_id, after, limit + 1)
            if len(newer) > limit:
                return {"messages": self.store.latest(channel_id, limit), "gap": True}
            return {"messages": newer}

        latest = self.store.latest(channel_id, limit)
        # floor 0: Discord already gave us the channel's oldest message (a short channel).
        more = len(latest) == limit or (floor != 0 and (not latest or int(latest[0]["id"]) >= floor))
        return {"messages": latest, "more_before": more}

    # ------------------------------------------------------------------ actions
    def _expand_mentions(self, channel_id: int, content: str) -> str:
        """'@Alice' typed on the phone becomes a real <@id> ping for authors seen recently."""
        authors = self.store.recent_authors(channel_id)
        if not authors:
            return content

        def sub(m: re.Match) -> str:
            uid = authors.get(m.group(1).lower())
            return "<@" + str(uid) + ">" if uid else m.group(0)

        return re.sub(r"(?<![\w<])@([^\s@<>]+)", sub, content)

    async def send(
        self, channel_id: int, content: str, nonce: str | None, reply_to: int | None
    ) -> dict:
        content = emojize((content or "").strip())
        if not content:
            raise BackendError(400, "empty_message")
        if len(content) > MAX_CONTENT:
            raise BackendError(400, "too_long", "max " + str(MAX_CONTENT) + " characters")
        if self.backend.channel_info(channel_id) is None:
            raise BackendError(404, "unknown_channel")

        return await self._once(
            nonce, lambda: self.backend.send(channel_id, self._expand_mentions(channel_id, content), nonce, reply_to)
        )

    async def forward(self, channel_id: int, message_id: int, to_channel: int, nonce: str | None) -> dict:
        """Discord's own forward: the message shows up in `to_channel` with a Forwarded label.
        Counted against the send limit like any message. A repeated nonce gets the first answer
        even if the source channel has since become unreadable."""
        if self.backend.channel_info(to_channel) is None:
            raise BackendError(404, "unknown_channel")

        def check_source() -> None:
            if self.backend.channel_info(channel_id) is None:
                raise BackendError(404, "unknown_channel")

        return await self._once(
            nonce, lambda: self.backend.forward(channel_id, message_id, to_channel, nonce), preflight=check_source
        )

    async def send_photo(
        self, channel_id: int, content: str, nonce: str | None, reply_to: int | None, data: bytes
    ) -> dict:
        content = emojize((content or "").strip())
        if len(content) > MAX_CONTENT:
            raise BackendError(400, "too_long", "max " + str(MAX_CONTENT) + " characters")
        if self.backend.channel_info(channel_id) is None:
            raise BackendError(404, "unknown_channel")
        generation = self._session_gen
        backend = self.backend

        async def post() -> dict:
            try:
                photo = await asyncio.to_thread(clean_photo, data)
            except ValueError as e:
                raise BackendError(400, "bad_photo", str(e))
            if generation != self._session_gen or backend is not self.backend:
                raise BackendError(409, "session_changed", "sign-in changed while preparing the photo")
            return await backend.send_photo(
                channel_id, self._expand_mentions(channel_id, content), nonce, reply_to, photo, "photo.jpg"
            )

        return await self._once(nonce, post)

    async def send_voice(self, channel_id: int, nonce: str | None, reply_to: int | None, data: bytes) -> dict:
        """A recording from the phone, sent as a real Discord voice message (OGG/Opus +
        duration + waveform, converted here with ffmpeg)."""
        from .media import to_voice_message

        if self.backend.channel_info(channel_id) is None:
            raise BackendError(404, "unknown_channel")
        generation = self._session_gen
        backend = self.backend

        async def post() -> dict:
            try:
                ogg, secs, wave = await asyncio.to_thread(to_voice_message, data)
            except RuntimeError as e:
                raise BackendError(501, "no_ffmpeg", str(e))
            except ValueError as e:
                raise BackendError(400, "bad_audio", str(e))
            if generation != self._session_gen or backend is not self.backend:
                raise BackendError(409, "session_changed", "sign-in changed while preparing the recording")
            return await backend.send_voice(channel_id, nonce, reply_to, ogg, secs, wave)

        return await self._once(nonce, post)

    async def _once(self, nonce: str | None, post, *, preflight=None) -> dict:
        """Run `post()` once per nonce: a retry of a send already performed (or still being
        performed) gets the same answer instead of a second message. Rate limited."""
        now = time.monotonic()
        for k in [k for k, (t, _) in self._sends.items() if now - t > NONCE_TTL]:
            del self._sends[k]
        if nonce and nonce in self._sends:
            return await asyncio.shield(self._sends[nonce][1])

        if preflight is not None:
            preflight()
        wait = self.bucket.take()
        if wait:
            raise RateLimited(wait)

        fut: asyncio.Future = asyncio.get_running_loop().create_future()
        if nonce:
            self._sends[nonce] = (now, fut)
        try:
            msg = await post()
        except (Exception, asyncio.CancelledError) as e:
            # A reset or an expired nonce may have admitted a different send.
            if nonce and nonce in self._sends and self._sends[nonce][1] is fut:
                del self._sends[nonce]
            if isinstance(e, asyncio.CancelledError):
                fut.cancel()
            else:
                fut.set_exception(e)
                fut.exception()  # mark retrieved; concurrent waiters still see it
            raise
        fut.set_result(msg)
        return msg

    def _own_message(self, channel_id: int, message_id: int) -> dict:
        """Edit and delete act only on the user's own messages that we have seen."""
        if self.backend.channel_info(channel_id) is None:
            raise BackendError(404, "unknown_channel")
        msg = self.store.get(message_id)
        if msg is None or msg.get("channel") != str(channel_id):
            raise BackendError(404, "unknown_message")
        if not msg.get("mine"):
            raise BackendError(403, "not_yours", "you can only change your own messages")
        return msg

    async def edit(self, channel_id: int, message_id: int, content: str) -> dict:
        content = emojize((content or "").strip())
        if not content:
            raise BackendError(400, "empty_message")
        if len(content) > MAX_CONTENT:
            raise BackendError(400, "too_long", "max " + str(MAX_CONTENT) + " characters")
        self._own_message(channel_id, message_id)
        wait = self.bucket.take()
        if wait:
            raise RateLimited(wait)
        msg = await self.backend.edit(channel_id, message_id, self._expand_mentions(channel_id, content))
        self.ingest_edit(msg)
        return msg

    async def delete(self, channel_id: int, message_id: int) -> None:
        self._own_message(channel_id, message_id)
        await self.backend.delete(channel_id, message_id)
        self.ingest_delete(channel_id, message_id)

    async def react(self, channel_id: int, message_id: int, emoji: str, on: bool) -> None:
        if not EMOJI_KEY_RE.match(emoji or ""):
            raise BackendError(400, "bad_emoji")
        if self.backend.channel_info(channel_id) is None:
            raise BackendError(404, "unknown_channel")
        msg = self.store.get(message_id)
        if msg is None or msg.get("channel") != str(channel_id):
            raise BackendError(404, "unknown_message")
        # The gateway echoes the change back; that event updates the message for every
        # phone, so there is nothing to apply here.
        await self.backend.react(channel_id, message_id, emoji, on)

    async def set_status(self, status: str) -> str:
        if status not in STATUSES:
            raise BackendError(400, "bad_status", "one of " + ", ".join(STATUSES))
        await self.backend.set_status(status)
        self.hub.publish("presence", status=status)
        return status

    async def mentions(self, before: int | None, limit: int) -> dict:
        """Recent pings across every readable channel, newest first. Not cached: these are
        scattered single messages, and the cache must stay gap-free per channel."""
        limit = max(1, min(MENTIONS_MAX, limit))
        found = await self.backend.mentions(before, limit)
        guild_names = {g["id"]: g["name"] for g in self.backend.guilds()}
        out = []
        for msg in found.messages:
            ch = self.backend.channel_info(int(msg["channel"]))
            if ch is None:
                continue  # a channel this relay doesn't show (allowlist, permissions)
            out.append({**msg, "where": where(ch, guild_names)})
        # `next` pages from the last ping Discord returned, shown or not: a page whose
        # pings were all in hidden channels must not end the inbox early.
        return {"messages": out, "more": found.raw_count >= limit, "next": found.last_id}

    async def pins(self, channel_id: int) -> dict:
        if self.backend.channel_info(channel_id) is None:
            raise BackendError(404, "unknown_channel")
        return {"channel": str(channel_id), "messages": await self.backend.pins(channel_id)}

    async def emojis(self, channel_id: int) -> dict:
        """React picker: the custom emoji of the channel's server (none in DMs)."""
        info = self.backend.channel_info(channel_id)
        if info is None:
            raise BackendError(404, "unknown_channel")
        guild = int(info.get("guild") or 0)
        raw = await self.backend.emojis(guild) if guild != DM_GUILD else []
        return {"channel": str(channel_id), "emojis": emoji_choices(raw)}

    async def gifs(self, query: str) -> dict:
        """GIF picker: search, or trending when the query is empty."""
        query = " ".join((query or "").split())[:80]
        raw = await self.backend.gifs(query)
        return {"query": query, "gifs": [g for g in (gif_result(x) for x in raw[:30]) if g]}

    async def typing(self, channel_id: int) -> None:
        if self.backend.channel_info(channel_id) is None:
            raise BackendError(404, "unknown_channel")
        await self.backend.typing(channel_id)
