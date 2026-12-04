from symrelay.media import shrink
from symrelay.render import Resolvers, emojize, to_html, to_text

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
