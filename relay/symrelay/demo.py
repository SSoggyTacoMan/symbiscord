"""A fake Discord, so the phone UI can be built and tested with no bot token.

`python -m symrelay --demo` serves two small servers where a few friendly
fake users chat, type, @mention you and react to what you send.
"""

from __future__ import annotations

import asyncio
import itertools
import random
import time

from .core import BackendError, MentionsPage, Relay
from .highlight import HighlightInput
from .render import Resolvers, apply_reaction, avatar_path, editable, forwarded_html, reaction, to_html, to_text

DISCORD_EPOCH_MS = 1420070400000
ME_ID = 900000000000000001

USERS = {
    910000000000000001: ("Aino", "#f47fff"),
    910000000000000002: ("Ville", "#57f287"),
    910000000000000003: ("Kaisa", None),
    910000000000000004: ("Petteri", "#fee75c"),
}
DM_GUILD = 0
GUILDS = [
    # Direct messages, shown to the phone as one pseudo-server like the real bridge does.
    (DM_GUILD, "Direct Messages", [
        (940000000000000001, "Aino", None),
        (940000000000000002, "Ville", None),
    ]),
    (920000000000000001, "Nokia Nostalgia", [
        (930000000000000001, "general", "Text"),
        (930000000000000002, "symbian-dev", "Text"),
        (930000000000000003, "n8-photos", "Media"),
    ]),
    (920000000000000002, "Night Owls", [
        (930000000000000011, "lounge", None),
        (930000000000000012, "music", None),
    ]),
]
LINES = [
    "anyone still daily-driving an N8? :)",
    "the **Belle** refresh honestly aged well",
    "just flashed Delight again, `InstallServer` is a lifesaver",
    "that AMOLED in a dark room though \U0001f60d",
    "who wants to see my 12MP xenon shots",
    "_carl zeiss_ supremacy",
    "pushing a fix for the QML listview tonight",
    "brb, charging",
    "lol",
    "check https://example.org/nokia-archive",
    "> 2011 called\nand it wants its phone back. no wait, I want it back",
    "ok but ||the E7 keyboard|| tho",
]
REPLIES = ["nice", "haha same", "agreed", "wait really?", "\U0001f44d", "on it", "sending from a Symbian phone?? legend"]


_last_snowflake = 0


def snowflake(ts: float | None = None) -> int:
    """Discord-shaped id. Like real snowflakes, ids made for "now" only ever grow
    (Discord's low bits hold an increment, not noise); unread counts depend on it."""
    global _last_snowflake
    ms = int((ts if ts is not None else time.time()) * 1000)
    sf = ((ms - DISCORD_EPOCH_MS) << 22) | random.randint(0, (1 << 12) - 1)
    if ts is None:
        sf = max(sf, _last_snowflake + 1)
        _last_snowflake = sf
    return sf


class DemoBackend:
    def __init__(self, autoplay: bool = True, seed: int | None = None):
        self.ready = False
        self.autoplay = autoplay
        self.rng = random.Random(seed)
        self.relay: Relay | None = None
        self._task: asyncio.Task | None = None
        self._channels = {
            cid: {"id": str(cid), "name": name, "category": cat, "position": i, "topic": "",
                  "guild": str(gid), "last_message_id": None, "kind": "dm" if gid == DM_GUILD else "text",
                  **({"icon": avatar_path(name, 40)} if gid == DM_GUILD else {})}
            for gid, _, chans in GUILDS
            for i, (cid, name, cat) in enumerate(chans)
        }
        self._history: dict[int, list[dict]] = {cid: [] for cid in self._channels}
        self._forward_bodies: dict[str, str] = {}
        self._status = "online"
        self._seed_history()
        general = self._history[930000000000000001]
        self._pinned = {930000000000000001: [general[0]["id"], general[3]["id"]]}

    # ---------------------------------------------------------------- rendering
    def _resolvers(self) -> Resolvers:
        return Resolvers(
            user=lambda i: "you" if i == ME_ID else (USERS.get(i) or (None,))[0],
            channel=lambda i: (self._channels.get(i) or {}).get("name"),
        )

    def _make(self, cid: int, author_id: int, raw: str, ts: float | None = None,
              nonce: str | None = None, reply_to: int | None = None) -> dict:
        r = self._resolvers()
        mine = author_id == ME_ID
        name, color = ("you", None) if mine else USERS[author_id]
        mid = snowflake(ts)
        text = to_text(raw, r)
        reply = None
        if reply_to:
            ref = next((m for m in self._history[cid] if m["id"] == str(reply_to)), None)
            if ref:
                reply = {"id": ref["id"], "author": ref["author"]["name"], "text": ref["text"][:80]}
        mentioned = {ME_ID} if "<@" + str(ME_ID) + ">" in raw else set()
        guild_id = int(self._channels[cid]["guild"])
        highlight = False
        if self.relay is not None:
            highlight = self.relay.is_highlight(HighlightInput(
                text=text, author_id=author_id, mentioned_user_ids=mentioned, mentioned_role_ids=set(),
                mentions_everyone="@everyone" in raw, reply_to_mine=self.relay.replies_to_mine(reply_to),
                is_mine=mine), guild_id or None) or (guild_id == DM_GUILD and not mine)
        return {
            "id": str(mid), "channel": str(cid), "guild": str(guild_id),
            "author": {"id": str(author_id), "name": name, "avatar": avatar_path(name), "color": color, "bot": False},
            "text": text, "html": to_html(raw, r), "ts": int((ts or time.time())), "edited": False,
            "mine": mine, "highlight": highlight, "nonce": nonce, "reply": reply,
            "attachments": [], "embeds": [], "reactions": [],
            **({"raw": editable(raw)} if mine else {}),
        }

    def _author_for(self, cid: int, seeding: bool = False) -> int:
        """Anyone in a server channel; in a DM only the other person (or you, in history)."""
        if self._channels[cid]["guild"] != str(DM_GUILD):
            return self.rng.choice(list(USERS))
        partner = next(u for u, (n, _) in USERS.items() if n == self._channels[cid]["name"])
        return self.rng.choice([partner, ME_ID]) if seeding else partner

    def _seed_history(self) -> None:
        now = time.time()
        for cid in self._channels:
            t = now - 3600 * 3
            for i in range(self.rng.randint(25, 70)):
                t += self.rng.randint(20, 240)
                author = self._author_for(cid, seeding=True)
                msg = self._make(cid, author, self.rng.choice(LINES), ts=t)
                self._history[cid].append(msg)
            self._channels[cid]["last_message_id"] = int(self._history[cid][-1]["id"])
        # Leave one channel empty to exercise the "say hi" state.
        self._history[930000000000000012] = []
        self._channels[930000000000000012]["last_message_id"] = None

    # ---------------------------------------------------------------- Backend API
    async def start(self, relay: Relay) -> None:
        self.relay = relay
        self.ready = True
        relay.set_ready(True)
        if self.autoplay:
            self._task = asyncio.create_task(self._chatter())

    async def stop(self) -> None:
        if self._task:
            self._task.cancel()

    def me(self) -> dict:
        return {"id": str(ME_ID), "name": "You (demo)", "avatar": avatar_path("Y"), "status": self._status}

    def guilds(self) -> list[dict]:
        return [{"id": str(gid), "name": name, "icon": avatar_path("@" if gid == DM_GUILD else name, 48)}
                for gid, name, _ in GUILDS]

    def channels(self, guild_id: int) -> list[dict]:
        return [dict(c) for c in self._channels.values() if c["guild"] == str(guild_id)]

    def channel_info(self, channel_id: int) -> dict | None:
        c = self._channels.get(channel_id)
        return dict(c) if c else None

    def bot_role_ids(self, guild_id: int) -> set[int]:
        return set()

    async def history(self, channel_id: int, limit: int, before: int | None = None,
                      after: int | None = None) -> list[dict]:
        msgs = self._history.get(channel_id, [])
        if before is not None:
            msgs = [m for m in msgs if int(m["id"]) < before]
            return msgs[-limit:]
        if after is not None:
            return [m for m in msgs if int(m["id"]) > after][:limit]
        return msgs[-limit:]

    def _post(self, cid: int, msg: dict) -> None:
        self._history[cid].append(msg)
        self._channels[cid]["last_message_id"] = int(msg["id"])
        assert self.relay is not None
        self.relay.ingest(msg)

    async def send(self, channel_id: int, content: str, nonce: str | None, reply_to: int | None) -> dict:
        if content.strip().lower() == "/fail":
            raise BackendError(403, "forbidden", "demo: pretend Discord refused this")
        await asyncio.sleep(0.15)  # a touch of realistic latency
        msg = self._make(channel_id, ME_ID, content, nonce=nonce, reply_to=reply_to)
        self._post(channel_id, msg)
        if self.autoplay:
            asyncio.create_task(self._respond(channel_id, int(msg["id"])))
        return msg

    async def send_photo(self, channel_id: int, content: str, nonce: str | None, reply_to: int | None,
                         data: bytes, filename: str) -> dict:
        await asyncio.sleep(0.15)
        self.last_photo = data
        msg = self._make(channel_id, ME_ID, content, nonce=nonce, reply_to=reply_to)
        msg["attachments"] = [{"name": filename, "size": len(data), "image": True, "w": None, "h": None,
                               "thumb": None}]
        self._post(channel_id, msg)
        return msg

    async def typing(self, channel_id: int) -> None:
        return None

    def _find(self, channel_id: int, message_id: int) -> dict:
        msg = next((m for m in self._history.get(channel_id, []) if m["id"] == str(message_id)), None)
        if msg is None:
            raise BackendError(404, "unknown_message")
        return msg

    async def edit(self, channel_id: int, message_id: int, content: str) -> dict:
        old = self._find(channel_id, message_id)
        new = self._make(channel_id, ME_ID, content, reply_to=int(old["reply"]["id"]) if old.get("reply") else None)
        new.update(id=old["id"], ts=old["ts"], edited=True, reactions=old.get("reactions", []),
                   attachments=old.get("attachments", []))
        self._history[channel_id][self._history[channel_id].index(old)] = new
        return new

    async def delete(self, channel_id: int, message_id: int) -> None:
        self._history[channel_id].remove(self._find(channel_id, message_id))
        self._forward_bodies.pop(str(message_id), None)

    async def react(self, channel_id: int, message_id: int, emoji: str, on: bool) -> None:
        msg = self._find(channel_id, message_id)
        assert self.relay is not None
        # What Discord's gateway would echo back to us.
        name, _, emoji_id = emoji.partition(":")
        entry = reaction(name, emoji_id or None, 1, False)
        if entry is not None:
            delta = 1 if on else -1
            reactions = apply_reaction(msg.get("reactions"), entry, delta, True)
            history = self._history[channel_id]
            history[history.index(msg)] = dict(msg, reactions=reactions)
            self.relay.ingest_reaction(channel_id, message_id, entry, delta, True)

    async def set_status(self, status: str) -> None:
        self._status = status

    async def mentions(self, before: int | None, limit: int) -> MentionsPage:
        found = [m for msgs in self._history.values() for m in msgs
                 if m["highlight"] and not m["mine"] and (before is None or int(m["id"]) < before)]
        found.sort(key=lambda m: int(m["id"]), reverse=True)
        page = found[:limit]
        return MentionsPage(page, len(page), page[-1]["id"] if page else "")

    async def forward(self, channel_id: int, message_id: int, to_channel: int, nonce: str | None) -> dict:
        src = self._find(channel_id, message_id)
        if to_channel not in self._channels:
            raise BackendError(404, "unknown_channel")
        msg = self._make(to_channel, ME_ID, "", nonce=nonce)
        msg.pop("raw", None)  # a forward can't be edited
        body = self._forward_bodies.get(src["id"], src["html"])
        self._forward_bodies[msg["id"]] = body
        msg.update(text=src["text"], html=forwarded_html(body), attachments=list(src.get("attachments", [])),
                   embeds=list(src.get("embeds", [])), gif=src.get("gif"), voice=src.get("voice"))
        self._post(to_channel, msg)
        return msg

    async def emojis(self, guild_id: int) -> list[dict]:
        if guild_id != 920000000000000001:
            return []
        return [{"name": "nokia_tune", "id": 950000000000000001, "animated": False},
                {"name": "n8", "id": 950000000000000002, "animated": False},
                {"name": "spinning_snake", "id": 950000000000000003, "animated": True},
                {"name": "retired", "id": 950000000000000004, "available": False}]

    async def pins(self, channel_id: int) -> list[dict]:
        ids = self._pinned.get(channel_id, [])
        return [m for m in reversed(self._history.get(channel_id, [])) if m["id"] in ids]

    async def send_voice(self, channel_id: int, nonce: str | None, reply_to: int | None,
                         ogg: bytes, secs: float, waveform: str) -> dict:
        self.last_voice = (ogg, secs, waveform)
        msg = self._make(channel_id, ME_ID, "", nonce=nonce, reply_to=reply_to)
        msg["text"] = msg["html"] = ""
        msg["voice"] = {"src": "/voice?u=https%3A%2F%2Fcdn.discordapp.com%2Fdemo%2Fvoice-message.ogg",
                        "secs": int(secs + 0.5), "wave": "", "opus": True}
        self._post(channel_id, msg)
        return msg

    async def gifs(self, query: str) -> list[dict]:
        words = [(query or "trending").replace(" ", "-"), "cat", "dance"]
        return [{"id": str(i), "title": w, "url": "https://tenor.com/view/" + w + "-" + str(i),
                 "src": "https://media.tenor.com/demo" + str(i) + "abcdeAAAPo/" + w + ".mp4",
                 "gif_src": "https://media.tenor.com/demo" + str(i) + "abcdeAAAAC/" + w + ".gif",
                 "preview": "https://media.tenor.com/demo" + str(i) + "abcdeAAAAe/" + w + ".png",
                 "width": 220, "height": 160} for i, w in enumerate(words)]

    # ---------------------------------------------------------------- fake activity
    async def _respond(self, cid: int, reply_to: int) -> None:
        uid = self._author_for(cid)
        await asyncio.sleep(1.5)
        self.relay.ingest_typing(cid, uid, USERS[uid][0])
        await asyncio.sleep(2.5)
        self._post(cid, self._make(cid, uid, self.rng.choice(REPLIES), reply_to=reply_to))

    async def _chatter(self) -> None:
        texty = [c for c in self._channels if c != 930000000000000012]
        for n in itertools.count():
            await asyncio.sleep(self.rng.uniform(6, 14))
            # DMs ping you every time, so keep them rare.
            cid = self.rng.choice(texty if n % 7 == 6 else [c for c in texty if c < 940000000000000000])
            uid = self._author_for(cid)
            self.relay.ingest_typing(cid, uid, USERS[uid][0])
            await asyncio.sleep(self.rng.uniform(1.5, 3.5))
            line = self.rng.choice(LINES)
            if n % 5 == 4:
                line = "hey <@" + str(ME_ID) + "> you around?"
            self._post(cid, self._make(cid, uid, line))
