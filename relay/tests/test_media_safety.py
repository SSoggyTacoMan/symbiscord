"""Untrusted media from Discord must not make the relay read other files, fetch URLs or
run out of memory."""
import io
import shutil
import struct
import subprocess
import zlib

import pytest
from PIL import Image

from symrelay.media import shrink, to_mp3

needs_ffmpeg = pytest.mark.skipif(not shutil.which("ffmpeg"), reason="ffmpeg missing")


def _audio(fmt_args: list[str], tmp_path, name: str) -> bytes:
    out = tmp_path / name
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "sine=f=300:d=1", *fmt_args, str(out)],
                   check=True)
    return out.read_bytes()


@needs_ffmpeg
@pytest.mark.parametrize(("args", "name"), [
    (["-c:a", "libopus"], "a.ogg"),          # Discord voice messages
    (["-c:a", "libmp3lame"], "a.mp3"),
    (["-c:a", "aac"], "a.m4a"),              # the phone's recordings
    ([], "a.wav"),
])
def test_real_audio_still_converts(args, name, tmp_path):
    assert to_mp3(_audio(args, tmp_path, name))[:3] in (b"ID3", b"\xff\xfb", b"\xff\xf3", b"\xff\xf2")


@needs_ffmpeg
def test_playlists_and_lists_cannot_open_other_files(tmp_path):
    secret = tmp_path / "secret.wav"
    secret.write_bytes(_audio([], tmp_path, "s.wav"))
    hls = ("#EXTM3U\n#EXT-X-TARGETDURATION:1\n#EXTINF:1,\nfile://" + str(secret) + "\n#EXT-X-ENDLIST\n").encode()
    concat = ("ffconcat version 1.0\nfile '" + str(secret) + "'\n").encode()
    remote = b"#EXTM3U\n#EXT-X-TARGETDURATION:1\n#EXTINF:1,\nhttp://127.0.0.1:9/x.ts\n#EXT-X-ENDLIST\n"
    for evil in (hls, concat, remote):
        with pytest.raises(ValueError):
            to_mp3(evil)


def _png_header_only(w: int, h: int) -> bytes:
    """A tiny PNG that claims to be w x h: decoding it would need w*h*4 bytes."""
    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    ihdr = struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(b"")) + chunk(b"IEND", b"")


def test_shrink_refuses_huge_pictures_before_decoding():
    with pytest.raises(ValueError, match="too large"):
        shrink(_png_header_only(8000, 8000), 120, False)


def test_shrink_still_takes_normal_pictures():
    buf = io.BytesIO()
    Image.new("RGB", (2000, 1500), (10, 20, 30)).save(buf, "PNG")
    assert shrink(buf.getvalue(), 120, False)[:2] == b"\xff\xd8"


def test_ffmpeg_is_always_limited_to_audio_formats_and_local_files(monkeypatch):
    # Recent ffmpeg refuses the tricks above on its own; older builds (like a distro's) may
    # not, so the relay must always pass its own whitelists.
    seen = []

    def run(cmd, **kw):
        seen.append(cmd)
        return subprocess.CompletedProcess(cmd, 0, stdout=b"x", stderr=b"")

    monkeypatch.setattr(subprocess, "run", run)
    monkeypatch.setattr(shutil, "which", lambda _: "/usr/bin/ffmpeg")
    to_mp3(b"anything")
    cmd = seen[0]
    i = cmd.index("-i")
    assert cmd[cmd.index("-protocol_whitelist") + 1] == "file" and cmd.index("-protocol_whitelist") < i
    assert "hls" not in cmd[cmd.index("-format_whitelist") + 1] and cmd.index("-format_whitelist") < i
