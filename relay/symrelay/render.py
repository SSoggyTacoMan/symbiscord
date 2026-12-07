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


# ---------------------------------------------------------------------- GIFs
# Chat GIFs come as Tenor/Giphy "gifv" embeds (really MP4s) or as .gif attachments. The
# phone can only animate GIFs (QML AnimatedImage), so each is mapped to a small real GIF:
# Tenor's "tinygif" rendition (code AAAAM, ~220 px), Giphy's 200w.gif, or the attachment.
# The relay shrinks it further at /gif; direct mode loads the URL itself.
# Mirrored in phone/qml/js/direct.js (gifUrl, messageGif): keep them in step.
GIF_SIZE = 200
GIF_MAX_BYTES = 3 * 1024 * 1024     # bigger attachments stay a still picture

_TENOR = re.compile(r"^https://(?:media\d*|c)\.tenor\.com/([A-Za-z0-9_-]{6,})/([A-Za-z0-9_.-]+?)\.(?:gif|mp4|webm|png|webp|jpg)$")
_GIPHY = re.compile(r"^https://(?:media\d*|i)\.giphy\.com/media/(?:v1\.[^/]+/)?([A-Za-z0-9]+)/")


def gif_url(url: str | None) -> str | None:
    """A small animated GIF for a Tenor/Giphy/Discord media URL, or None."""
    if not url:
        return None
    m = _TENOR.match(url)
    if m:
        return "https://media.tenor.com/" + m.group(1)[:-5] + "AAAAM/" + m.group(2) + ".gif"
    m = _GIPHY.match(url)
    if m:
        return "https://media.giphy.com/media/" + m.group(1) + "/200w.gif"
    host = url.split("/")[2].lower() if url.startswith("https://") and url.count("/") >= 3 else ""
    if (host == "cdn.discordapp.com" or host.endswith(".discordapp.net")) and url.split("?")[0].lower().endswith(".gif"):
        return url
    return None


def gif_path(url: str, size: int = GIF_SIZE) -> str:
    from urllib.parse import quote

    return "/gif?s=" + str(size) + "&u=" + quote(url, safe="")


def message_gif(attachments: list[dict], embeds: list[dict]) -> dict | None:
    """The message's first GIF as {src, thumb, w, h}: src animates (/gif), thumb is the
    still shown until it's tapped. Works on Discord's JSON for attachments and embeds."""
    for a in attachments:
        name = (a.get("filename") or "").lower()
        if (a.get("content_type") == "image/gif" or name.endswith(".gif")) and (a.get("size") or 0) <= GIF_MAX_BYTES:
            u = a.get("proxy_url") or a.get("url")
            if u:
                return {"src": gif_path(u), "thumb": media_path(u, 240), "w": a.get("width"), "h": a.get("height")}
    for e in embeds:
        if e.get("type") not in ("gifv", "image"):
            continue
        thumb = e.get("thumbnail") or {}
        video = e.get("video") or {}
        src = gif_url(video.get("url")) or gif_url(e.get("url")) or gif_url(thumb.get("url"))
        if not src:
            continue
        still = thumb.get("proxy_url") or thumb.get("url")
        return {"src": gif_path(src), "thumb": media_path(still, 240) if still else None,
                "w": thumb.get("width") or video.get("width"), "h": thumb.get("height") or video.get("height")}
    return None


# ---------------------------------------------------------------------- voice
# Voice messages are OGG/Opus attachments with duration_secs + waveform. The N8 can't
# play Opus, so the relay serves them as MP3 at /voice. Plain audio files (what direct
# mode sends: AAC/AMR) map the same way. Mirrored in direct.js (messageVoice).
WAVE_BARS = 40


def wave_bars(waveform: str | None, bars: int = WAVE_BARS) -> str:
    """Discord's base64 waveform (up to 256 amplitude bytes) -> `bars` digits 1-9."""
    if not waveform:
        return ""
    import base64

    try:
        amp = base64.b64decode(waveform + "=" * (-len(waveform) % 4), validate=True)
    except ValueError:
        return ""
    if not amp:
        return ""
    out = []
    for i in range(bars):
        a, b = i * len(amp) // bars, max(i * len(amp) // bars + 1, (i + 1) * len(amp) // bars)
        peak = max(amp[a:b]) if amp[a:b] else 0
        out.append(str(1 + peak * 8 // 255))
    return "".join(out)


def voice_path(url: str) -> str:
    from urllib.parse import quote

    return "/voice?u=" + quote(url, safe="")


def message_voice(attachments: list[dict]) -> dict | None:
    """The message's voice message or audio file as {src, secs, wave, opus}."""
    for a in attachments:
        ct = (a.get("content_type") or "").lower()
        name = (a.get("filename") or "").lower()
        voice = a.get("duration_secs") is not None
        if not (voice or ct.startswith("audio/")):
            continue
        u = a.get("url") or a.get("proxy_url")
        if not u:
            continue
        opus = voice or "ogg" in ct or "opus" in ct or name.endswith((".ogg", ".opus"))
        return {"src": voice_path(u), "secs": int((a.get("duration_secs") or 0) + 0.5),
                "wave": wave_bars(a.get("waveform")), "opus": opus}
    return None


def gif_result(item: dict) -> dict | None:
    """One entry of Discord's GIF search (GET /gifs/search, /gifs/trending-gifs) for the
    phone's picker: `url` is what gets sent (Discord unfurls it into the GIF), `preview`
    a still for the grid, `src` the animation."""
    page = item.get("url") or ""
    if not page.startswith("https://"):
        return None
    anim = gif_url(item.get("gif_src")) or gif_url(item.get("src"))
    still = item.get("preview")
    return {
        "url": page,
        "title": snippet(item.get("title") or "", 60),
        "preview": media_path(still, 112) if still else None,
        "src": gif_path(anim) if anim else None,
        "w": item.get("width"), "h": item.get("height"),
    }


def avatar_path(name: str, size: int = 40) -> str:
    """Generated letter avatar for users without one (and for the demo)."""
    from urllib.parse import quote

    return "/avatar?s=" + str(size) + "&name=" + quote(name, safe="")


def forwarded_html(body: str) -> str:
    """A forwarded message: a dim label line above the original's text."""
    label = _font(DIM_COLOR, "<i>Forwarded</i>")
    return label + "<br>" + body if body else label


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


# A server's own emoji, for the phone's react picker. `raw` is Discord's emoji objects
# (name, id, animated, available). Ones Discord has switched off (a lost boost level)
# are left out, and so is any name the reaction key couldn't carry.
EMOJI_NAME_RE = re.compile(r"^[A-Za-z0-9_~]{1,32}$")
MAX_SERVER_EMOJIS = 500  # a fully boosted server: 250 still + 250 animated


def emoji_choices(raw: list[dict]) -> list[dict]:
    out = []
    for e in raw or []:
        name, eid = str(e.get("name") or ""), str(e.get("id") or "")
        if e.get("available") is False or not EMOJI_NAME_RE.match(name) or not eid.isdigit() or len(eid) > 20:
            continue
        out.append({"key": name + ":" + eid, "label": ":" + name + ":", "animated": bool(e.get("animated"))})
    out.sort(key=lambda c: (c["label"].lower(), c["key"]))
    return out[:MAX_SERVER_EMOJIS]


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
