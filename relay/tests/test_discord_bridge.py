from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock

import discord
import pytest

from symrelay.core import BackendError
from symrelay.discord_bridge import Bridge


@pytest.fixture
def bridge(monkeypatch):
    monkeypatch.setattr(Bridge, "_wire", lambda self: None)
    bridge = Bridge("unused-test-token")
    bridge.relay = Mock(is_highlight=Mock(return_value=False), replies_to_mine=Mock(return_value=False))
    return bridge


@pytest.mark.parametrize("reference_type", [0, 1], ids=["reply", "forward"])
def test_render_uses_snapshot_only_for_forward(bridge, reference_type):
    state = bridge.client._connection
    channel = SimpleNamespace(id=930000000000000001, guild=None)
    original = {
        "id": "910000000000000001",
        "type": 0,
        "content": "original",
        "author": {"id": "900000000000000001", "username": "tester", "avatar": None, "discriminator": "0"},
        "timestamp": "2026-12-03T12:00:00+00:00",
        "edited_timestamp": None,
        "mentions": [],
        "mention_roles": [],
    }
    message = state.create_message(channel=channel, data={
        **original,
        "id": "910000000000000002",
        "type": 19 if reference_type == 0 else 0,
        "content": "outer content",
        "message_reference": {"type": reference_type, "message_id": original["id"], "channel_id": str(channel.id)},
        "referenced_message": original,
        "message_snapshots": [{"message": {
            "type": 0,
            "content": "snapshot **text**",
            "timestamp": original["timestamp"],
            "edited_timestamp": None,
            "attachments": [{
                "id": "920000000000000001",
                "filename": "loop.gif",
                "content_type": "image/gif",
                "url": "https://cdn.discordapp.com/attachments/1/2/loop.gif",
                "proxy_url": "https://media.discordapp.net/attachments/1/2/loop.gif",
                "size": 128,
                "width": 32,
                "height": 24,
            }],
            "embeds": [{"type": "rich", "title": "Snapshot card", "description": "Details"}],
        }}],
    })
    state.user = message.author

    result = bridge.render(message)

    if reference_type == 1:
        assert result["mine"]
        assert result["text"] == "snapshot **text**"
        assert result["html"] == '<font color="#949ba4"><i>Forwarded</i></font><br>snapshot <b>text</b>'
        assert [a["name"] for a in result["attachments"]] == ["loop.gif"]
        assert [e["title"] for e in result["embeds"]] == ["Snapshot card"]
        assert result["gif"]["src"].startswith("/gif?")
        assert result["reply"] is None
        assert "raw" not in result
    else:
        assert result["text"] == result["html"] == result["raw"] == "outer content"
        assert result["reply"]["id"] == original["id"]
        assert result["attachments"] == result["embeds"] == []
        assert result["gif"] is None


@pytest.mark.parametrize("nonce", [None, "phone-nonce"])
async def test_forward_bridge_uses_partial_message_and_renders_result(bridge, monkeypatch, nonce):
    reference = discord.MessageReference(message_id=3, channel_id=1, type=discord.MessageReferenceType.forward)
    partial = SimpleNamespace(to_reference=Mock(return_value=reference))
    source = SimpleNamespace(get_partial_message=Mock(return_value=partial))
    destination = SimpleNamespace(id=2)
    monkeypatch.setattr(bridge, "_channel", {1: source, 2: destination}.__getitem__)
    response = {"id": "4"}
    request = AsyncMock(return_value=response)
    monkeypatch.setattr(bridge.client.http, "request", request)
    result = object()
    create_message = Mock(return_value=result)
    monkeypatch.setattr(discord, "Message", create_message)
    render = Mock(return_value={"id": "4", "channel": "2"})
    monkeypatch.setattr(bridge, "render", render)

    assert await bridge.forward(1, 3, 2, nonce) == {"id": "4", "channel": "2"}
    source.get_partial_message.assert_called_once_with(3)
    partial.to_reference.assert_called_once_with(type=discord.MessageReferenceType.forward)
    request.assert_awaited_once()
    route = request.call_args.args[0]
    assert route.method == "POST" and route.url.endswith("/channels/2/messages")
    payload = {"message_reference": reference.to_dict()}
    if nonce:
        payload.update(nonce=nonce, enforce_nonce=True)
    assert request.call_args.kwargs["json"] == payload
    create_message.assert_called_once_with(state=bridge.client._connection, channel=destination, data=response)
    render.assert_called_once_with(result)


@pytest.mark.parametrize(("exception", "upstream_status", "status", "code"), [
    (discord.NotFound, 404, 404, "unknown_message"),
    (discord.Forbidden, 403, 403, "forbidden"),
    (discord.HTTPException, 503, 502, "discord_error"),
])
async def test_forward_bridge_maps_discord_errors(bridge, monkeypatch, exception, upstream_status, status, code):
    response = SimpleNamespace(status=upstream_status, reason="Discord error")
    reference = discord.MessageReference(message_id=3, channel_id=1, type=discord.MessageReferenceType.forward)
    partial = SimpleNamespace(to_reference=Mock(return_value=reference))
    source = SimpleNamespace(get_partial_message=Mock(return_value=partial))
    monkeypatch.setattr(bridge, "_channel", {1: source, 2: SimpleNamespace(id=2)}.__getitem__)
    request = AsyncMock(side_effect=exception(response, "failure"))
    monkeypatch.setattr(bridge.client.http, "request", request)

    with pytest.raises(BackendError) as err:
        await bridge.forward(1, 3, 2, None)

    assert (err.value.status, err.value.code) == (status, code)


async def test_emojis_bridge_reads_guild_cache(bridge, monkeypatch):
    guild = SimpleNamespace(emojis=[
        SimpleNamespace(name="wave", id=123, animated=True, available=True),
        SimpleNamespace(name="retired", id=456, animated=False, available=False),
    ])
    get_guild = Mock(side_effect={1: guild}.get)
    monkeypatch.setattr(bridge.client, "get_guild", get_guild)

    assert await bridge.emojis(1) == [
        {"name": "wave", "id": 123, "animated": True, "available": True},
        {"name": "retired", "id": 456, "animated": False, "available": False},
    ]
    assert await bridge.emojis(2) == []
