from symrelay.media import shrink
from symrelay.render import Resolvers, emoji_choices, emojize, forwarded_html, to_html, to_text

R = Resolvers(user=lambda i: {1: "Aino"}.get(i), role=lambda i: "mods", channel=lambda i: "general")


def test_text_resolves_mentions_and_emoji():
    assert to_text("hi <@1> in <#5> <:pog:123> \U0001f44d", R) == "hi @Aino in #general :pog: :thumbs_up:"
    assert to_text("<@!99>", R) == "@unknown"


def test_html_escapes_untrusted_input():
    out = to_html("<script>alert(1)</script> & <b>x</b>", R)
    assert "<script>" not in out and "&lt;script&gt;" in out and "&amp;" in out
    assert "<b>x</b>" not in out


def test_emojize_preserves_custom_markup_next_to_shortcodes():
    assert emojize(":thumbs_up:<:thumbs_up:123><a:thumbs_up:456>:thumbs_up:") == (
        "👍<:thumbs_up:123><a:thumbs_up:456>👍"
    )


def test_html_markdown_subset():
    out = to_html("**bold** *it* __u__ `co*de*` ||sp|| ~~gone~~", R)
    assert "<b>bold</b>" in out and "<i>it</i>" in out and "<u>u</u>" in out
    assert "co*de*" in out  # markdown not applied inside code
    assert "[spoiler]" in out and "sp" not in out.replace("[spoiler]", "")


def test_html_mentions_and_newlines():
    out = to_html("hey <@1>\nline2 @everyone", R)
    assert '<font color="#c9cdfb"><b>@Aino</b></font>' in out
    assert "<br>" in out and "<b>@everyone</b>" in out


def test_snake_case_words_are_not_italicised():
    assert "<i>" not in to_html("my_var_name and file_name.py", R)


def test_shrink_circle_and_thumb():
    import io

    from PIL import Image

    buf = io.BytesIO()
    Image.new("RGBA", (500, 300), (255, 0, 0, 128)).save(buf, "PNG")
    out = Image.open(io.BytesIO(shrink(buf.getvalue(), 40, True)))
    assert out.size == (40, 40) and out.format == "JPEG"
    out = Image.open(io.BytesIO(shrink(buf.getvalue(), 120, False)))
    assert out.size == (120, 72)


def test_gif_mapping_matches_tenor_giphy_and_discord():
    from symrelay.render import gif_url, message_gif

    assert gif_url("https://media.tenor.com/k0X2Lc8gU6EAAAPo/cat-jam.mp4") == \
        "https://media.tenor.com/k0X2Lc8gU6EAAAAM/cat-jam.gif"
    assert gif_url("https://media1.giphy.com/media/v1.Y2lk/abc123/giphy.mp4") == \
        "https://media.giphy.com/media/abc123/200w.gif"
    assert gif_url("https://cdn.discordapp.com/attachments/1/2/a.gif") == "https://cdn.discordapp.com/attachments/1/2/a.gif"
    assert gif_url("https://cdn.discordapp.com/attachments/1/2/a.png") is None
    assert gif_url("https://example.com/x.gif") is None
    g = message_gif([], [{"type": "gifv", "url": "https://tenor.com/view/x-1",
                          "thumbnail": {"url": "https://media.tenor.com/abcdefghijkAAAAe/x.png", "width": 4, "height": 3},
                          "video": {"url": "https://media.tenor.com/abcdefghijkAAAPo/x.mp4"}}])
    assert g["src"].startswith("/gif?s=200&u=https%3A%2F%2Fmedia.tenor.com%2FabcdefghijkAAAAM%2Fx.gif")
    assert g["thumb"].startswith("/media?s=240&u=") and (g["w"], g["h"]) == (4, 3)
    big = [{"filename": "a.gif", "content_type": "image/gif", "size": 50_000_000, "url": "https://cdn.discordapp.com/a.gif"}]
    assert message_gif(big, []) is None
    assert message_gif([], [{"type": "rich", "title": "t"}]) is None


def test_shrink_gif_keeps_animation_and_limits_size():
    import io

    from PIL import Image

    from symrelay.media import shrink_gif

    frames = [Image.new("RGB", (480, 270), (i * 20, 0, 255 - i * 20)) for i in range(12)]
    buf = io.BytesIO()
    frames[0].save(buf, "GIF", save_all=True, append_images=frames[1:], duration=80, loop=0)
    out = shrink_gif(buf.getvalue(), 200)
    with Image.open(io.BytesIO(out)) as im:
        assert im.format == "GIF" and im.size == (200, 112) and im.n_frames == 12
    try:
        shrink_gif(b"\x89PNG not a gif", 200)
    except Exception:
        pass
    else:
        raise AssertionError("non-GIF accepted")


def test_forwarded_html():
    assert forwarded_html("hi") == '<font color="#949ba4"><i>Forwarded</i></font><br>hi'
    assert forwarded_html("") == '<font color="#949ba4"><i>Forwarded</i></font>'


def test_emoji_choices_sorts_and_filters_before_capping():
    raw = [{"name": f"emoji_{i:03}", "id": i + 1} for i in reversed(range(501))]
    raw.extend([
        {"name": "A" * 32, "id": "1" * 20, "animated": True},
        {"name": "A" * 33, "id": "1"},
        {"name": "another", "id": "1" * 21},
        {"name": "disabled", "id": "2", "available": False},
    ])

    choices = emoji_choices(raw)

    assert choices == (
        [{"key": "A" * 32 + ":" + "1" * 20, "label": ":" + "A" * 32 + ":", "animated": True}]
        + [{"key": f"emoji_{i:03}:{i + 1}", "label": f":emoji_{i:03}:", "animated": False} for i in range(499)]
    )
