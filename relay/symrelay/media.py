"""Image proxy: fetch Discord CDN images, shrink them to phone size, cache on disk.

Why JPEG with the background baked in: Qt 4 on Symbian decodes small baseline
JPEGs fast and draws opaque images without alpha blending. A round avatar is
therefore a square JPEG whose corners are already the chat background colour:
the phone gets a circle for free instead of a costly clip/mask in QML 1.1.
"""

from __future__ import annotations

import asyncio
import hashlib
import io
import logging
import re
from pathlib import Path
from urllib.parse import urlparse

import aiohttp
from PIL import Image, ImageDraw, ImageFont, ImageOps

log = logging.getLogger("symrelay.media")

BG = (0, 0, 0)  # matches the QML theme's chat background (bgChat, true black)
MAX_FETCH = 8 * 1024 * 1024
MIN_SIZE, MAX_SIZE = 16, 360
PALETTE = [(88, 101, 242), (59, 165, 92), (250, 166, 26), (237, 66, 69), (235, 69, 158), (69, 168, 237)]


def allowed_url(url: str) -> bool:
    """Only Discord's own CDNs. Anything else would make the relay an open proxy (SSRF)."""
    try:
        p = urlparse(url)
    except ValueError:
        return False
    host = (p.hostname or "").lower()
    return p.scheme == "https" and (
        host == "cdn.discordapp.com" or host == "media.discordapp.net" or host.endswith(".discordapp.net")
    )


GIF_HOSTS = ("media.tenor.com", "media.giphy.com")

# Emoji pictures the phone has no font for (the reaction bar). One pinned Twemoji
# release on one host, and only its 72x72 PNG files: never anything else on jsDelivr.
# Keep the version in step with phone/tools/gen_emoji_pics.py and imageprovider.cpp.
TWEMOJI_RE = re.compile(r"https://cdn\.jsdelivr\.net/gh/jdecked/twemoji@17\.0\.3/assets/72x72/[0-9a-f]{1,6}(?:-[0-9a-f]{1,6}){0,9}\.png")


def allowed_twemoji_url(url: str) -> bool:
    return bool(TWEMOJI_RE.fullmatch(url))  # fullmatch: `$` would let a trailing newline in


def allowed_media_url(url: str) -> bool:
    """Discord's CDNs, Tenor's and Giphy's media hosts (GIF stills and the GIF picker),
    and Twemoji's pictures. Fixed hosts only, so the relay never becomes an open proxy."""
    if allowed_url(url) or allowed_twemoji_url(url):
        return True
    try:
        p = urlparse(url)
    except ValueError:
        return False
    return p.scheme == "https" and (p.hostname or "").lower() in GIF_HOSTS


def allowed_gif_url(url: str) -> bool:
    """Discord-hosted media, or a .gif on Tenor's/Giphy's media hosts."""
    if allowed_url(url):
        return True
    return allowed_media_url(url) and urlparse(url).path.lower().endswith(".gif")


GIF_MAX_FRAMES = 90
GIF_MAX_OUT = 1536 * 1024


def shrink_gif(data: bytes, size: int) -> bytes:
    """An animated GIF at most `size` px wide, frames on the chat background, at most
    GIF_MAX_FRAMES frames (longer ones are sampled) and about GIF_MAX_OUT bytes."""
    from PIL import ImageSequence

    with Image.open(io.BytesIO(data)) as im:
        if im.format != "GIF":
            raise ValueError("not a GIF")
        w, h = im.size
        if w < 1 or h < 1 or w * h > 4_000_000:
            raise ValueError("GIF too large")
        n = getattr(im, "n_frames", 1)
        step = max(1, -(-n // GIF_MAX_FRAMES))
        frames, durations = [], []
        for i, fr in enumerate(ImageSequence.Iterator(im)):
            if i % step:
                continue
            rgba = fr.convert("RGBA")
            flat = Image.new("RGB", rgba.size, BG)
            flat.paste(rgba, (0, 0), rgba)
            frames.append(flat)
            durations.append(max(20, int(fr.info.get("duration", 100) or 100)) * step)
    out = b""
    for width in (size, size * 3 // 4, size // 2):
        scale = min(1.0, width / w)
        dims = (max(1, round(w * scale)), max(1, round(h * scale)))
        small = [f.resize(dims, Image.LANCZOS).quantize(colors=128) for f in frames]
        buf = io.BytesIO()
        small[0].save(buf, "GIF", save_all=True, append_images=small[1:], duration=durations,
                      loop=0, optimize=False, disposal=1)
        out = buf.getvalue()
        if len(out) <= GIF_MAX_OUT:
            break
    return out


# ---------------------------------------------------------------------- voice (ffmpeg)
VOICE_MAX_SECS = 300
# ffmpeg guesses the input format from the bytes, and some formats (HLS playlists, concat
# lists, image sequences) make it open other files or URLs. Anyone in a server can post such
# a file as "audio", so only real audio containers are read, and only from the temp file.
FFMPEG_FORMATS = "ogg,mp3,mov,matroska,wav,amr,aac,flac"


def _ffmpeg() -> str:
    import shutil

    exe = shutil.which("ffmpeg")
    if not exe:
        raise RuntimeError("ffmpeg is not installed on the relay")
    return exe


def _run_ffmpeg(data: bytes, args: list[str], suffix: str = ".in") -> bytes:
    """ffmpeg on a temp file (MP4/M4A needs a seekable input), output on stdout."""
    import subprocess
    import tempfile

    with tempfile.NamedTemporaryFile(suffix=suffix) as f:
        f.write(data)
        f.flush()
        p = subprocess.run([_ffmpeg(), "-v", "error", "-nostdin",
                            "-protocol_whitelist", "file", "-format_whitelist", FFMPEG_FORMATS,
                            "-i", f.name, "-vn", "-t", str(VOICE_MAX_SECS), *args,
                            "pipe:1"], capture_output=True, timeout=120)
    if p.returncode != 0 or not p.stdout:
        raise ValueError("couldn't convert the audio: " + p.stderr.decode("utf-8", "replace")[-200:])
    return p.stdout


def to_mp3(data: bytes) -> bytes:
    """Any audio Discord holds (voice messages are OGG/Opus) -> a small MP3 the N8 plays."""
    return _run_ffmpeg(data, ["-ac", "1", "-ar", "22050", "-c:a", "libmp3lame", "-b:a", "32k", "-f", "mp3"])


def to_voice_message(data: bytes) -> tuple[bytes, float, str]:
    """A recording from the phone (AAC/AMR/WAV) -> (OGG/Opus, seconds, base64 waveform),
    which is what Discord wants for a voice message."""
    import base64

    pcm = _run_ffmpeg(data, ["-ac", "1", "-ar", "8000", "-f", "s16le"])
    n = len(pcm) // 2
    secs = n / 8000.0
    if secs < 0.3:
        raise ValueError("recording too short")
    samples = memoryview(pcm[: n * 2]).cast("h")
    buckets = min(256, max(1, n // 80))
    peaks = []
    for i in range(buckets):
        chunk = samples[i * n // buckets:(i + 1) * n // buckets]
        peaks.append(max((abs(x) for x in chunk), default=0))
    top = max(peaks) or 1
    wave = bytes(min(255, p * 255 // top) for p in peaks)
    ogg = _run_ffmpeg(data, ["-ac", "1", "-ar", "48000", "-c:a", "libopus", "-b:a", "32k",
                             "-application", "voip", "-f", "ogg"])
    return ogg, round(secs, 2), base64.b64encode(wave).decode()


def clamp_size(raw: str | None, default: int = 120) -> int:
    try:
        return max(MIN_SIZE, min(MAX_SIZE, int(raw or default)))
    except ValueError:
        return default


def _circle(img: Image.Image, size: int) -> Image.Image:
    # Draw the mask at 4x and downsample: cheap anti-aliasing for the edge.
    big = size * 4
    mask = Image.new("L", (big, big), 0)
    ImageDraw.Draw(mask).ellipse((0, 0, big - 1, big - 1), fill=255)
    mask = mask.resize((size, size), Image.LANCZOS)
    out = Image.new("RGB", (size, size), BG)
    out.paste(img, (0, 0), mask)
    return out


SHRINK_MAX_PIXELS = 30_000_000  # an 8 MB file can claim far more; check before decoding


def shrink(data: bytes, size: int, circle: bool) -> bytes:
    with Image.open(io.BytesIO(data)) as im:
        w, h = im.size  # read from the header: nothing is decoded yet
        if w < 1 or h < 1 or w * h > SHRINK_MAX_PIXELS:
            raise ValueError("picture too large")
        im.seek(0)  # first frame of GIF/animated WebP
        im = ImageOps.exif_transpose(im)
        rgba = im.convert("RGBA")
    flat = Image.new("RGB", rgba.size, BG)
    flat.paste(rgba, (0, 0), rgba)
    if circle:
        flat = ImageOps.fit(flat, (size, size), Image.LANCZOS)
        flat = _circle(flat, size)
    else:
        flat.thumbnail((size, size), Image.LANCZOS)
    buf = io.BytesIO()
    flat.save(buf, "JPEG", quality=60 if size <= 160 else 70, optimize=True, progressive=False)
    return buf.getvalue()


PHOTO_MAX_PIXELS = 40_000_000   # a 12 MP phone photo is far below; refuses decompression bombs
PHOTO_MAX_SIDE = 2560


def clean_photo(data: bytes) -> bytes:
    """A picture sent from the phone -> a JPEG safe to post: a real JPEG/PNG, no bigger
    than PHOTO_MAX_SIDE, with no EXIF (a phone photo's location must not leak). The
    app already sends a small clean JPEG; that passes through unchanged.
    Raises ValueError for anything that isn't such a picture."""
    try:
        with Image.open(io.BytesIO(data)) as im:
            fmt = im.format
            w, h = im.size
            if fmt not in ("JPEG", "PNG"):
                raise ValueError("not a JPEG or PNG picture")
            if w < 1 or h < 1 or w * h > PHOTO_MAX_PIXELS:
                raise ValueError("picture too large")
            clean = fmt == "JPEG" and max(w, h) <= PHOTO_MAX_SIDE and not im.info.get("exif") \
                and "icc_profile" not in im.info and not im.info.get("comment") \
                and not any(marker == "APP1" and payload.startswith((
                    b"http://ns.adobe.com/xap/1.0/\0", b"http://ns.adobe.com/xmp/extension/\0"
                )) for marker, payload in getattr(im, "applist", ()))
            if clean:
                im.load()  # proves the data decodes
                return data
            im = ImageOps.exif_transpose(im)
            rgba = im.convert("RGBA")
    except ValueError:
        raise
    except Exception as e:  # PIL raises many kinds for bad data
        raise ValueError("couldn't read the picture") from e
    flat = Image.new("RGB", rgba.size, (255, 255, 255))
    flat.paste(rgba, (0, 0), rgba)
    flat.thumbnail((PHOTO_MAX_SIDE, PHOTO_MAX_SIDE), Image.LANCZOS)
    buf = io.BytesIO()
    flat.save(buf, "JPEG", quality=85)
    return buf.getvalue()


def letter_avatar(name: str, size: int) -> bytes:
    name = name.strip() or "?"
    color = PALETTE[int(hashlib.md5(name.encode()).hexdigest(), 16) % len(PALETTE)]
    big = size * 4
    img = Image.new("RGB", (big, big), BG)
    d = ImageDraw.Draw(img)
    d.ellipse((0, 0, big - 1, big - 1), fill=color)
    try:
        font = ImageFont.load_default(size=int(big * 0.5))
    except TypeError:  # very old Pillow
        font = ImageFont.load_default()
    d.text((big / 2, big / 2), name[0].upper(), fill=(255, 255, 255), font=font, anchor="mm")
    img = img.resize((size, size), Image.LANCZOS)
    buf = io.BytesIO()
    img.save(buf, "JPEG", quality=70)
    return buf.getvalue()


class MediaCache:
    def __init__(self, root: Path):
        self.root = root
        self.root.mkdir(parents=True, exist_ok=True)
        self._session: aiohttp.ClientSession | None = None
        self._inflight: dict[str, asyncio.Future] = {}

    async def close(self) -> None:
        if self._session:
            await self._session.close()

    def _path(self, key: str) -> Path:
        h = hashlib.sha1(key.encode()).hexdigest()
        return self.root / h[:2] / (h + ".jpg")

    async def _cached(self, key: str, produce) -> bytes:
        path = self._path(key)
        if path.is_file():
            return path.read_bytes()
        if key in self._inflight:  # coalesce: ten avatars of the same user = one fetch
            return await asyncio.shield(self._inflight[key])
        fut = asyncio.get_running_loop().create_future()
        self._inflight[key] = fut
        try:
            data = await produce()
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
            fut.set_result(data)
            return data
        except Exception as e:
            fut.set_exception(e)
            fut.exception()
            raise
        finally:
            self._inflight.pop(key, None)

    async def _fetch(self, url: str) -> bytes:
        if self._session is None:
            self._session = aiohttp.ClientSession(
                timeout=aiohttp.ClientTimeout(total=15),
                headers={"User-Agent": "symrelay/1.0"},
            )
        async with self._session.get(url, allow_redirects=False) as r:
            if r.status != 200:
                raise ValueError("upstream status " + str(r.status))
            if r.content_length and r.content_length > MAX_FETCH:
                raise ValueError("too large")
            data = await r.content.read(MAX_FETCH + 1)
            if len(data) > MAX_FETCH:
                raise ValueError("too large")
            return data

    async def image(self, url: str, size: int, circle: bool) -> bytes:
        async def produce() -> bytes:
            raw = await self._fetch(url)
            return await asyncio.to_thread(shrink, raw, size, circle)

        return await self._cached(url + "|" + str(size) + "|" + str(circle), produce)

    async def gif(self, url: str, size: int) -> bytes:
        async def produce() -> bytes:
            raw = await self._fetch(url)
            return await asyncio.to_thread(shrink_gif, raw, size)

        return await self._cached("gif|" + url + "|" + str(size), produce)

    async def voice(self, url: str) -> bytes:
        async def produce() -> bytes:
            raw = await self._fetch(url)
            return await asyncio.to_thread(to_mp3, raw)

        return await self._cached("voice|" + url, produce)

    async def avatar(self, name: str, size: int) -> bytes:
        async def produce() -> bytes:
            return await asyncio.to_thread(letter_avatar, name, size)

        return await self._cached("letter|" + name + "|" + str(size), produce)
