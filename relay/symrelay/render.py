"""Turn Discord message content into phone-friendly text.

Two outputs per message:
  text  plain text (for copy, previews, notification snippets)
  html  a tiny subset of HTML that Qt Quick 1.1's Text.StyledText renders
        cheaply: <b>, <i>, <u>, <font color>, <br>. No tables, no images, no CSS.

Doing this on the relay, not the phone, is deliberate: regex-heavy markdown
parsing in QML's JS engine on a 680 MHz ARM11 would cost frames during scroll.
"""

from __future__ import annotations

import html
import re
from datetime import datetime, timezone
from typing import Callable

try:  # Symbian fonts have no colour emoji; show :shortcodes: instead of tofu boxes.
    import emoji as _emoji
except ImportError:  # pragma: no cover
    _emoji = None

MENTION_COLOR = "#c9cdfb"
CODE_COLOR = "#e8a87c"
LINK_COLOR = "#00a8fc"
DIM_COLOR = "#949ba4"

USER_RE = re.compile(r"<@!?(\d+)>")
ROLE_RE = re.compile(r"<@&(\d+)>")
CHANNEL_RE = re.compile(r"<#(\d+)>")
CUSTOM_EMOJI_RE = re.compile(r"<a?:(\w+):\d+>")
TIMESTAMP_RE = re.compile(r"<t:(-?\d+)(?::[tTdDfFR])?>")
URL_RE = re.compile(r"https?://[^\s<]+")

Resolver = Callable[[int], "str | None"]


class Resolvers:
    """Callbacks that map snowflakes to names. Missing names fall back to 'unknown'."""

    def __init__(
        self,
        user: Resolver = lambda _id: None,
        role: Resolver = lambda _id: None,
        channel: Resolver = lambda _id: None,
    ):
        self.user, self.role, self.channel = user, role, channel


def _fmt_ts(unix: int) -> str:
    try:
        return datetime.fromtimestamp(unix, tz=timezone.utc).astimezone().strftime("%d %b %Y %H:%M")
    except (OverflowError, OSError, ValueError):
        return str(unix)


def demojize(text: str) -> str:
    if _emoji is None:
        return text
    return _emoji.demojize(text)


def emojize(text: str) -> str:
    """:shortcode: (the names demojize shows on the phone) back to emoji, for sending."""
    if _emoji is None or ":" not in text:
        return text
    parts = []
    start = 0
    for token in CUSTOM_EMOJI_RE.finditer(text):
        parts.append(_emoji.emojize(text[start:token.start()]))
        parts.append(token.group())
        start = token.end()
    parts.append(_emoji.emojize(text[start:]))
    return "".join(parts)


def editable(raw: str) -> str:
    """Your own message's content for the edit box: as sent, emoji as :shortcodes:."""
    return demojize(raw).replace("\ufe0f", "")


def to_text(raw: str, r: Resolvers) -> str:
    """Resolve mentions/emoji/timestamps into readable plain text."""
    s = USER_RE.sub(lambda m: "@" + (r.user(int(m.group(1))) or "unknown"), raw)
    s = ROLE_RE.sub(lambda m: "@" + (r.role(int(m.group(1))) or "role"), s)
    s = CHANNEL_RE.sub(lambda m: "#" + (r.channel(int(m.group(1))) or "channel"), s)
    s = CUSTOM_EMOJI_RE.sub(lambda m: ":" + m.group(1) + ":", s)
    s = TIMESTAMP_RE.sub(lambda m: _fmt_ts(int(m.group(1))), s)
    return demojize(s)


def _font(color: str, inner: str, bold: bool = False) -> str:
    if bold:
        inner = "<b>" + inner + "</b>"
    return '<font color="' + color + '">' + inner + "</font>"


def to_html(raw: str, r: Resolvers) -> str:
    """Render the StyledText subset. Input is untrusted: escape first, then add tags."""
    stash: list[str] = []

    def keep(fragment: str) -> str:
        stash.append(fragment)
        return "\x00" + str(len(stash) - 1) + "\x00"

    s = raw
    # 1) Code first, so nothing inside it is treated as markdown or mentions.
    s = re.sub(
        r"```(?:\w+\n)?(.*?)```",
        lambda m: keep(_font(CODE_COLOR, html.escape(m.group(1).strip("\n")).replace("\n", "<br>"))),
        s,
        flags=re.S,
    )
    s = re.sub(r"`([^`\n]+)`", lambda m: keep(_font(CODE_COLOR, html.escape(m.group(1)))), s)
    # 2) Mentions and friends become pre-rendered spans.
    s = USER_RE.sub(lambda m: keep(_font(MENTION_COLOR, "@" + html.escape(r.user(int(m.group(1))) or "unknown"), True)), s)
    s = ROLE_RE.sub(lambda m: keep(_font(MENTION_COLOR, "@" + html.escape(r.role(int(m.group(1))) or "role"), True)), s)
    s = CHANNEL_RE.sub(lambda m: keep(_font(MENTION_COLOR, "#" + html.escape(r.channel(int(m.group(1))) or "channel"), True)), s)
    s = re.sub(r"@(everyone|here)\b", lambda m: keep(_font(MENTION_COLOR, "@" + m.group(1), True)), s)
    s = CUSTOM_EMOJI_RE.sub(lambda m: keep(_font(DIM_COLOR, ":" + html.escape(m.group(1)) + ":")), s)
    s = TIMESTAMP_RE.sub(lambda m: keep(_font(MENTION_COLOR, _fmt_ts(int(m.group(1))))), s)
    s = URL_RE.sub(lambda m: keep(_font(LINK_COLOR, html.escape(m.group(0)))), s)
    # 3) Escape the remaining user text, then apply inline markdown.
    s = html.escape(demojize(s), quote=False)
    s = re.sub(r"\|\|(.+?)\|\|", lambda m: _font(DIM_COLOR, "[spoiler]"), s)
    s = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", s)
    s = re.sub(r"__(.+?)__", r"<u>\1</u>", s)
    s = re.sub(r"(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?![\w*])", r"<i>\1</i>", s)
    s = re.sub(r"(?<![\w_])_(?!\s)(.+?)(?<!\s)_(?![\w_])", r"<i>\1</i>", s)
    s = re.sub(r"~~(.+?)~~", lambda m: _font(DIM_COLOR, m.group(1)), s)
    s = re.sub(r"^&gt; ?(.*)$", lambda m: _font(DIM_COLOR, "| " + m.group(1)), s, flags=re.M)
    s = s.replace("\n", "<br>")
    # 4) Put the stashed fragments back.
    return re.sub(r"\x00(\d+)\x00", lambda m: stash[int(m.group(1))], s)


def snippet(text: str, n: int = 80) -> str:
    text = " ".join(text.split())
    return text if len(text) <= n else text[: n - 1] + "…"


def media_path(url: str | None, size: int, circle: bool = False) -> str | None:
    """Relative URL of the relay's media proxy for a Discord CDN URL."""
    if not url:
        return None
    from urllib.parse import quote

    path = "/media?s=" + str(size) + "&u=" + quote(url, safe="")
    return path + "&shape=circle" if circle else path


def avatar_path(name: str, size: int = 40) -> str:
    """Generated letter avatar for users without one (and for the demo)."""
    from urllib.parse import quote

    return "/avatar?s=" + str(size) + "&name=" + quote(name, safe="")


# ---------------------------------------------------------------------- reactions
# A reaction as the phone sees it: `key` is what Discord's reaction endpoints take
# (the emoji itself, or name:id for a custom one), `label` what the phone shows.
EMOJI_KEY_RE = re.compile(r"^(?:[\w~]{1,32}:\d{1,20}|[#*0-9]?[^\x00-\x7f]{1,16})$")
MAX_REACTIONS = 20  # per message, as Discord caps distinct reactions


def reaction(name: str | None, emoji_id: int | str | None, count: int, me: bool) -> dict | None:
    if emoji_id:
        key = (name or "_") + ":" + str(emoji_id)
        label = ":" + (name or "emoji") + ":"
    elif name:
        key = name
        label = demojize(name).replace("️", "")
    else:
        return None
    return {"key": key, "label": label, "n": max(0, int(count)), "me": bool(me)}


def apply_reaction(reactions: list[dict] | None, entry: dict, delta: int, mine: bool) -> list[dict]:
    """A copy of `reactions` with one user's reaction added (delta 1) or removed (-1)."""
    out = [dict(r) for r in (reactions or [])]
    hit = next((r for r in out if r["key"] == entry["key"]), None)
    if hit is None:
        if delta <= 0 or len(out) >= MAX_REACTIONS:
            return out
        hit = {"key": entry["key"], "label": entry["label"], "n": 0, "me": False}
        out.append(hit)
    if mine:
        if hit["me"] == (delta > 0):
            return out  # already in that state (our own echo of a change we made)
        hit["me"] = delta > 0
    hit["n"] = max(0, hit["n"] + (1 if delta > 0 else -1))
    return [r for r in out if r["n"] > 0]
