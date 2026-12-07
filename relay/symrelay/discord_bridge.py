"""Discord gateway bridge, signed in as YOUR OWN Discord account (discord.py-self).

This is what Discord calls a self-bot and its Terms forbid: the account can be
terminated. The owner chose that knowingly (see the README's risk section). The
bridge behaves like a quiet client: it reads, sends what you type, marks read, and
never automates anything on its own.

DMs and group DMs appear to the phone as one pseudo-server, DM_GUILD ("0").
"""

from __future__ import annotations

import hashlib
import io
import logging

import discord

from .core import BackendError, MentionsPage, Relay
from .highlight import HighlightInput
from .render import (MAX_REACTIONS, Resolvers, avatar_path, editable, media_path, message_gif, message_voice,
                     forwarded_html, reaction, snippet, to_html, to_text)

log = logging.getLogger("symrelay.discord")

TEXTUAL = (discord.TextChannel,)  # includes announcement/news channels
PRIVATE = (discord.DMChannel, discord.GroupChannel)
DM_GUILD = 0
DM_LIMIT = 40  # most recent DM conversations shown on the phone


def _color(member) -> str | None:
    c = getattr(member, "color", None)
    return str(c) if c and c.value else None


class Bridge:
    def __init__(self, token: str, guild_allowlist: set[int] | None = None):
        # User accounts have no intents; member lists are left unrequested (lighter, and
        # less unusual than a client that downloads every member of every server).
        self.client = discord.Client(max_messages=2000, chunk_guilds_at_startup=False)
        self.token = token
        self.allow = guild_allowlist or set()
        self.relay: Relay | None = None
        self.ready = False
        self.on_fatal = None  # set by account.Account: called if Discord rejects the token
        self._wire()

    # ------------------------------------------------------------------ plumbing
    def _guild_ok(self, guild: discord.Guild | None) -> bool:
        return guild is not None and (not self.allow or guild.id in self.allow)

    def _readable(self, ch) -> bool:
        if isinstance(ch, PRIVATE):
            return True
        if not isinstance(ch, TEXTUAL) or not self._guild_ok(ch.guild):
            return False
        if ch.guild.me is None:
            return False  # can't check permissions yet: don't guess "readable"
        perms = ch.permissions_for(ch.guild.me)
        return perms.view_channel and perms.read_message_history

    def _wire(self) -> None:
        c = self.client

        @c.event
        async def on_ready():
            log.info("signed in as %s (%s), %d servers", c.user, c.user.id, len(c.guilds))
            self.relay.account_seen(str(c.user.id))
            self.ready = True
            self.relay.set_ready(True)
            self.relay.tree_changed()

        @c.event
        async def on_disconnect():
            if self.ready:
                self.ready = False
                self.relay.set_ready(False)

        @c.event
        async def on_resumed():
            self.ready = True
            self.relay.set_ready(True)

        @c.event
        async def on_message(m: discord.Message):
            if self._readable(m.channel):
                self.relay.ingest(self.render(m))

        @c.event
        async def on_message_edit(_before: discord.Message, after: discord.Message):
            if self._readable(after.channel):
                self.relay.ingest_edit(self.render(after))

        @c.event
        async def on_raw_message_delete(p: discord.RawMessageDeleteEvent):
            self.relay.ingest_delete(p.channel_id, p.message_id)

        def entry(e: discord.PartialEmoji):
            return reaction(e.name, e.id, 1, False)

        def me_id() -> int | None:
            return c.user.id if c.user else None

        @c.event
        async def on_raw_reaction_add(p: discord.RawReactionActionEvent):
            self.relay.ingest_reaction(p.channel_id, p.message_id, entry(p.emoji), 1, p.user_id == me_id())

        @c.event
        async def on_raw_reaction_remove(p: discord.RawReactionActionEvent):
            self.relay.ingest_reaction(p.channel_id, p.message_id, entry(p.emoji), -1, p.user_id == me_id())

        @c.event
        async def on_raw_reaction_clear(p: discord.RawReactionClearEvent):
            self.relay.ingest_reaction_clear(p.channel_id, p.message_id)

        @c.event
        async def on_raw_reaction_clear_emoji(p: discord.RawReactionClearEmojiEvent):
            e = entry(p.emoji)
            if e:
                self.relay.ingest_reaction_clear(p.channel_id, p.message_id, e["key"])

        @c.event
        async def on_typing(channel, user, _when):
            if self._readable(channel):
                name = getattr(user, "display_name", None) or getattr(user, "name", "someone")
                self.relay.ingest_typing(channel.id, user.id, name)

        @c.event
        async def on_raw_message_ack(p):
            # You read this channel on another device: clear it here too.
            self.relay.read_elsewhere(p.channel_id, p.message_id)

        async def tree(*_a):
            self.relay.tree_changed()

        for ev in ("on_guild_join", "on_guild_remove", "on_guild_channel_create",
                   "on_guild_channel_delete", "on_guild_channel_update", "on_guild_update",
                   "on_private_channel_create", "on_private_channel_delete"):
            c.event(_named(tree, ev))

    async def start(self, relay: Relay) -> None:
        self.relay = relay
        import asyncio

        self._task = asyncio.create_task(self.client.start(self.token))

        def done(t):
            if t.cancelled() or not t.exception():
                return
            e = t.exception()
            log.error("Discord client stopped: %r", e)
            if isinstance(e, discord.LoginFailure) and self.on_fatal:
                self.on_fatal("Discord rejected the token")

        self._task.add_done_callback(done)

    async def stop(self) -> None:
        await self.client.close()

    # ------------------------------------------------------------------ rendering
    def _resolvers(self, guild: discord.Guild | None) -> Resolvers:
        def user(i: int):
            m = guild.get_member(i) if guild else None
            u = m or self.client.get_user(i)
            return getattr(u, "display_name", None) if u else None

        return Resolvers(
            user=user,
            role=lambda i: (guild.get_role(i).name if guild and guild.get_role(i) else None),
            channel=lambda i: getattr(self.client.get_channel(i), "name", None),
        )

    def render(self, m: discord.Message) -> dict:
        guild = m.guild
        r = self._resolvers(guild)
        raw = m.content or ""
        # A forward carries the original in a snapshot; show that, under a "Forwarded" label.
        snaps = getattr(m, "message_snapshots", None) or []
        fwd = snaps[0] if snaps and m.reference is not None \
            and m.reference.type == discord.MessageReferenceType.forward else None
        if fwd is not None:
            raw = fwd.content or ""
        src_attachments = fwd.attachments if fwd is not None else m.attachments
        src_embeds = fwd.embeds if fwd is not None else m.embeds
        # Resolve names that only arrive inline with the message (no members intent needed).
        names = {u.id: u.display_name for u in m.mentions}
        base_user = r.user
        r.user = lambda i: names.get(i) or base_user(i)

        if m.type not in (discord.MessageType.default, discord.MessageType.reply):
            sys_text = m.system_content or str(m.type)
        else:
            sys_text = None

        text = to_text(raw, r) if raw else ""
        attachments = []
        for a in src_attachments:
            is_img = (a.content_type or "").startswith("image/")
            attachments.append({
                "name": a.filename,
                "size": a.size,
                "image": is_img,
                "w": a.width, "h": a.height,
                "thumb": media_path(a.proxy_url or a.url, 240) if is_img else None,
            })
        embeds = []
        for e in src_embeds[:2]:
            title = e.title or (e.author.name if e.author else None)
            desc = e.description or ""
            if title or desc:
                embeds.append({
                    "title": to_text(title or "", r),
                    "text": snippet(to_text(desc, r), 280),
                    "color": str(e.colour) if e.colour else None,
                })
        att_dicts = []
        for a in src_attachments:
            d = a.to_dict()
            if getattr(a, "duration", None) is not None:
                d["duration_secs"] = a.duration
            if getattr(a, "waveform", None):
                import base64

                d["waveform"] = base64.b64encode(a.waveform).decode()
            att_dicts.append(d)
        gif = message_gif(att_dicts, [e.to_dict() for e in src_embeds])
        voice = message_voice(att_dicts)
        # A message that is only a GIF link shows just the GIF, like Discord does.
        only_link = bool(gif) and not sys_text and raw.strip() != "" and " " not in raw.strip() \
            and any(raw.strip() == (e.url or "") for e in src_embeds)
        reactions = []
        for rx in m.reactions[:MAX_REACTIONS]:
            e = rx.emoji
            item = reaction(e, None, rx.count, rx.me) if isinstance(e, str) else reaction(e.name, e.id, rx.count, rx.me)
            if item:
                reactions.append(item)
        reply = None
        ref_id = m.reference.message_id if m.reference else None
        resolved = m.reference.resolved if m.reference and fwd is None else None
        if isinstance(resolved, discord.Message):
            reply = {
                "id": str(resolved.id),
                "author": resolved.author.display_name,
                "text": snippet(to_text(resolved.content or "", r) or "[attachment]", 80),
            }

        mine = self.client.user is not None and m.author.id == self.client.user.id
        dm = guild is None
        author = m.author
        av = author.display_avatar.replace(size=64, static_format="png").url if author.display_avatar else None
        highlight = self.relay.is_highlight(HighlightInput(
            text=text,
            author_id=author.id,
            mentioned_user_ids={u.id for u in m.mentions},
            mentioned_role_ids={ro.id for ro in m.role_mentions},
            mentions_everyone=m.mention_everyone,
            reply_to_mine=self.relay.replies_to_mine(ref_id),
            is_mine=mine,
        ), guild.id if guild else None) or (dm and not mine)  # a DM to you always counts

        return {
            "id": str(m.id),
            "channel": str(m.channel.id),
            "guild": str(guild.id) if guild else str(DM_GUILD),
            "author": {
                "id": str(author.id),
                "name": author.display_name,
                "avatar": media_path(av, 40, circle=True) if av else avatar_path(author.display_name),
                "color": _color(author),
                "bot": author.bot,
            },
            "text": sys_text or ("" if only_link else text),
            "html": ("<i>" + sys_text + "</i>") if sys_text else forwarded_html("" if only_link else to_html(raw, r))
            if fwd is not None else ("" if only_link else to_html(raw, r)),
            "system": bool(sys_text),
            "ts": int(m.created_at.timestamp()),
            "edited": m.edited_at is not None,
            "mine": mine,
            "highlight": highlight,
            "nonce": str(m.nonce) if m.nonce is not None else None,
            "reply": reply,
            "attachments": attachments,
            "embeds": embeds,
            "gif": gif,
            "voice": voice,
            "reactions": reactions,
            # Discord can't edit a forward.
            **({"raw": editable(raw)} if mine and not sys_text and fwd is None else {}),
        }

    # ------------------------------------------------------------------ Backend API
    def me(self) -> dict:
        u = self.client.user
        if u is None:
            return {"id": None, "name": "(connecting)", "avatar": None}
        av = u.display_avatar.replace(size=64, static_format="png").url
        status = str(self.client.status)
        return {"id": str(u.id), "name": u.display_name, "avatar": media_path(av, 40, circle=True),
                "status": "invisible" if status == "offline" else status}

    def guilds(self) -> list[dict]:
        out = []
        if self.client.private_channels:
            out.append({"id": str(DM_GUILD), "name": "Direct Messages", "icon": avatar_path("@", 48)})
        for g in sorted(self.client.guilds, key=lambda g: g.name.lower()):
            if not self._guild_ok(g):
                continue
            icon = g.icon.replace(size=64, static_format="png").url if g.icon else None
            out.append({
                "id": str(g.id),
                "name": g.name,
                "icon": media_path(icon, 48, circle=True) if icon else avatar_path(g.name, 48),
            })
        return out

    @staticmethod
    def _acked(ch) -> int | None:
        try:
            return ch.read_state.last_acked_id or None
        except Exception:
            return None

    def _chan(self, ch) -> dict:
        if isinstance(ch, PRIVATE):
            icon = None
            if isinstance(ch, discord.DMChannel):
                r = ch.recipient
                name, kind = (r.display_name if r else "Unknown user"), "dm"
                if r is not None and r.display_avatar:
                    av = r.display_avatar.replace(size=64, static_format="png").url
                    icon = media_path(av, 40, circle=True)
            else:
                name = ch.name or ", ".join(u.display_name for u in ch.recipients) or "Group"
                kind = "group"
            return {
                "id": str(ch.id),
                "name": name,
                "kind": kind,
                "icon": icon or avatar_path(name, 40),
                "category": None,
                "position": -(ch.last_message_id or 0),  # most recent conversation first
                "topic": "",
                "guild": str(DM_GUILD),
                "last_message_id": ch.last_message_id,
                "acked_id": self._acked(ch),
            }
        return {
            "id": str(ch.id),
            "name": ch.name,
            "kind": "text",
            "category": ch.category.name if ch.category else None,
            "position": (ch.category.position if ch.category else -1) * 10000 + ch.position,
            "topic": snippet(ch.topic or "", 120),
            "guild": str(ch.guild.id),
            "last_message_id": ch.last_message_id,
            "acked_id": self._acked(ch),
        }

    def channels(self, guild_id: int) -> list[dict]:
        if guild_id == DM_GUILD:
            chans = sorted((self._chan(ch) for ch in self.client.private_channels), key=lambda c: c["position"])
            return chans[:DM_LIMIT]
        g = self.client.get_guild(guild_id)
        if not self._guild_ok(g):
            return []
        chans = [self._chan(ch) for ch in g.text_channels if self._readable(ch)]
        return sorted(chans, key=lambda c: c["position"])

    def channel_info(self, channel_id: int) -> dict | None:
        ch = self.client.get_channel(channel_id)
        return self._chan(ch) if ch is not None and self._readable(ch) else None

    def bot_role_ids(self, guild_id: int) -> set[int]:
        g = self.client.get_guild(guild_id)
        return {r.id for r in g.me.roles} if g and g.me else set()

    def _channel(self, channel_id: int) -> discord.TextChannel:
        ch = self.client.get_channel(channel_id)
        if ch is None or not self._readable(ch):
            raise BackendError(404, "unknown_channel")
        return ch

    async def history(self, channel_id: int, limit: int, before: int | None = None,
                      after: int | None = None) -> list[dict]:
        ch = self._channel(channel_id)
        kwargs = {"limit": limit}
        if before:
            kwargs["before"] = discord.Object(id=before)
        if after:
            kwargs["after"] = discord.Object(id=after)
            kwargs["oldest_first"] = True
        try:
            msgs = [m async for m in ch.history(**kwargs)]
        except discord.Forbidden:
            raise BackendError(403, "forbidden", "you can't read this channel's history")
        msgs.sort(key=lambda m: m.id)
        return [self.render(m) for m in msgs]

    async def send(self, channel_id: int, content: str, nonce: str | None, reply_to: int | None) -> dict:
        ch = self._channel(channel_id)
        ref = None
        if reply_to:
            ref = discord.MessageReference(message_id=reply_to, channel_id=channel_id, fail_if_not_exists=False)
        try:
            m = await ch.send(
                content,
                nonce=nonce,
                reference=ref,
                mention_author=False,
                # Never let a phone typo mass-ping a server.
                allowed_mentions=discord.AllowedMentions(everyone=False, roles=False, users=True, replied_user=False),
            )
        except discord.Forbidden:
            raise BackendError(403, "forbidden", "you can't send messages here")
        except discord.HTTPException as e:
            raise BackendError(502, "discord_error", str(e.text or e)[:200])
        return self.render(m)

    async def send_photo(self, channel_id: int, content: str, nonce: str | None, reply_to: int | None,
                         data: bytes, filename: str) -> dict:
        ch = self._channel(channel_id)
        ref = None
        if reply_to:
            ref = discord.MessageReference(message_id=reply_to, channel_id=channel_id, fail_if_not_exists=False)
        try:
            m = await ch.send(
                content or None,
                file=discord.File(io.BytesIO(data), filename=filename),
                nonce=nonce,
                reference=ref,
                mention_author=False,
                allowed_mentions=discord.AllowedMentions(everyone=False, roles=False, users=True, replied_user=False),
            )
        except discord.Forbidden:
            raise BackendError(403, "forbidden", "you can't send pictures here")
        except discord.HTTPException as e:
            raise BackendError(502, "discord_error", str(e.text or e)[:200])
        return self.render(m)

    async def edit(self, channel_id: int, message_id: int, content: str) -> dict:
        pm = self._channel(channel_id).get_partial_message(message_id)
        try:
            m = await pm.edit(
                content=content,
                allowed_mentions=discord.AllowedMentions(everyone=False, roles=False, users=True, replied_user=False),
            )
        except discord.NotFound:
            raise BackendError(404, "unknown_message")
        except discord.Forbidden:
            raise BackendError(403, "forbidden", "you can't edit this message")
        except discord.HTTPException as e:
            raise BackendError(502, "discord_error", str(e.text or e)[:200])
        return self.render(m)

    async def delete(self, channel_id: int, message_id: int) -> None:
        pm = self._channel(channel_id).get_partial_message(message_id)
        try:
            await pm.delete()
        except discord.NotFound:
            pass  # already gone: that's what was asked
        except discord.Forbidden:
            raise BackendError(403, "forbidden", "you can't delete this message")
        except discord.HTTPException as e:
            raise BackendError(502, "discord_error", str(e.text or e)[:200])

    async def react(self, channel_id: int, message_id: int, emoji: str, on: bool) -> None:
        pm = self._channel(channel_id).get_partial_message(message_id)
        try:
            if on:
                await pm.add_reaction(emoji)
            else:
                await pm.remove_reaction(emoji, self.client.user)
        except discord.NotFound:
            raise BackendError(404, "unknown_message")
        except discord.Forbidden:
            raise BackendError(403, "forbidden", "you can't react here")
        except discord.HTTPException as e:
            raise BackendError(502, "discord_error", str(e.text or e)[:200])

    async def set_status(self, status: str) -> None:
        try:
            # edit_settings (the default) saves it to the account, like the official
            # clients do, so it sticks across sessions and devices.
            await self.client.change_presence(status=discord.Status(status))
        except discord.HTTPException as e:
            raise BackendError(502, "discord_error", str(e.text or e)[:200])

    async def mentions(self, before: int | None, limit: int) -> MentionsPage:
        try:
            found = [m async for m in self.client.recent_mentions(
                limit=limit, before=discord.Object(id=before) if before else discord.utils.MISSING)]
        except discord.HTTPException as e:
            raise BackendError(502, "discord_error", str(e.text or e)[:200])
        out = []
        for m in found:
            ch = self.client.get_channel(m.channel.id)
            if ch is not None and self._readable(ch):
                out.append(self.render(m))
        return MentionsPage(out, len(found), str(found[-1].id) if found else "")

    async def emojis(self, guild_id: int) -> list[dict]:
        # From the gateway's cache: no request to Discord for opening the picker.
        g = self.client.get_guild(guild_id)
        if g is None:
            return []
        return [{"name": e.name, "id": e.id, "animated": e.animated, "available": e.available} for e in g.emojis]

    async def forward(self, channel_id: int, message_id: int, to_channel: int, nonce: str | None) -> dict:
        from discord.http import Route

        src, dst = self._channel(channel_id), self._channel(to_channel)
        reference = src.get_partial_message(message_id).to_reference(type=discord.MessageReferenceType.forward)
        payload = {"message_reference": reference.to_dict()}
        if nonce:
            # The relay accepts longer nonces than Discord's 25-character limit.
            upstream_nonce = nonce if len(nonce) <= 25 else hashlib.sha256(nonce.encode()).hexdigest()[:25]
            payload.update(nonce=upstream_nonce, enforce_nonce=True)
        try:
            data = await self.client.http.request(Route("POST", "/channels/{channel_id}/messages", channel_id=dst.id),
                                                  json=payload)
            m = discord.Message(state=self.client._connection, channel=dst, data=data)
        except discord.NotFound:
            raise BackendError(404, "unknown_message")
        except discord.Forbidden:
            raise BackendError(403, "forbidden", "you can't send messages there")
        except discord.HTTPException as e:
            raise BackendError(502, "discord_error", str(e.text or e)[:200])
        return self.render(m)

    async def pins(self, channel_id: int) -> list[dict]:
        ch = self._channel(channel_id)
        try:
            return [self.render(m) async for m in ch.pins(limit=50)]
        except discord.Forbidden:
            raise BackendError(403, "forbidden", "you can't see this channel's pins")
        except discord.HTTPException as e:
            raise BackendError(502, "discord_error", str(e.text or e)[:200])

    async def send_voice(self, channel_id: int, nonce: str | None, reply_to: int | None,
                         ogg: bytes, secs: float, waveform: str) -> dict:
        """Discord's voice-message flow: get an upload URL, PUT the OGG there, then post
        a message with flag IS_VOICE_MESSAGE (8192), duration and waveform."""
        from discord.http import Route

        ch = self._channel(channel_id)
        http = self.client.http
        try:
            slot = (await http.get_attachment_urls(
                channel_id, [{"filename": "voice-message.ogg", "file_size": len(ogg), "id": "0"}]))["attachments"][0]
            await http.upload_to_cloud(slot["upload_url"], ogg)
            payload = {
                "flags": 8192,
                "content": "",
                "attachments": [{"id": "0", "filename": "voice-message.ogg",
                                 "uploaded_filename": slot["upload_filename"],
                                 "duration_secs": secs, "waveform": waveform}],
            }
            if nonce:
                payload["nonce"] = nonce
            if reply_to:
                payload["message_reference"] = {"message_id": str(reply_to), "channel_id": str(channel_id),
                                                "fail_if_not_exists": False}
            data = await http.request(Route("POST", "/channels/{channel_id}/messages", channel_id=channel_id),
                                      json=payload)
        except discord.Forbidden:
            raise BackendError(403, "forbidden", "you can't send voice messages here")
        except discord.HTTPException as e:
            raise BackendError(502, "discord_error", str(e.text or e)[:200])
        except (KeyError, IndexError, TypeError):
            raise BackendError(502, "discord_error", "unexpected upload answer from Discord")
        return self.render(discord.Message(state=self.client._connection, channel=ch, data=data))

    async def gifs(self, query: str) -> list[dict]:
        """Discord's own GIF search (Tenor), as the official clients use it."""
        from discord.http import Route

        params = {"media_format": "mp4", "provider": "tenor", "locale": "en-US"}
        try:
            if query:
                params["q"] = query
                data = await self.client.http.request(Route("GET", "/gifs/search"), params=params)
            else:
                data = await self.client.http.request(Route("GET", "/gifs/trending-gifs"), params=params)
        except discord.HTTPException as e:
            raise BackendError(502, "discord_error", str(e.text or e)[:200])
        return data if isinstance(data, list) else []

    async def ack(self, channel_id: int, message_id: int) -> None:
        ch = self.client.get_channel(channel_id)
        if ch is not None and self._readable(ch):
            await ch.read_state.ack(message_id)

    async def typing(self, channel_id: int) -> None:
        ch = self._channel(channel_id)
        try:
            await ch.typing()  # one-shot trigger (lasts ~10 s on Discord's side)
        except discord.HTTPException:
            pass


def _named(fn, name):
    async def handler(*a, **k):
        return await fn(*a, **k)

    handler.__name__ = name
    return handler
