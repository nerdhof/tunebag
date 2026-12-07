"""Shell in-process host: bag continuity and lifecycle seams (ADR-0013)."""

from __future__ import annotations

from pathlib import Path
from unittest.mock import patch
from uuid import UUID

import pytest

from tunebag.device_core_api import PlayablePath
from tunebag.device_shell_host import (
    ShellHostSession,
    _reset_bridge_for_tests,
    bridge_invoke,
    bridge_invoke_json,
    bridge_ping,
    bridge_start,
    bridge_stop,
    start_shell_host,
    stop_shell_host,
    ytdlp_cookies_for_shell,
)
from tunebag.domain import Platform, Stars
from tunebag.source import FakeSource


@pytest.fixture(autouse=True)
def _no_background_services(monkeypatch: pytest.MonkeyPatch) -> None:
    """Unit tests use in-process core only; no mDNS or peer listener threads."""
    monkeypatch.setenv("TUNEBAG_SHELL_SKIP_BACKGROUND", "1")
    _reset_bridge_for_tests()
    yield
    if bridge_ping():
        bridge_stop()
    _reset_bridge_for_tests()


def _start(
    tmp_path: Path,
    name: str = "shell-test",
    *,
    source: FakeSource | None = None,
) -> ShellHostSession:
    data_dir = tmp_path / name
    return start_shell_host(
        name=name,
        data_dir=data_dir,
        source=source or FakeSource(),
        origin_fetch=True,
        peer_host="127.0.0.1",
        peer_port=0,
    )


def test_start_creates_bag_layout_and_device_id(tmp_path: Path) -> None:
    session = _start(tmp_path)
    try:
        assert session.api.device_id is not None
        assert session.data_dir.is_dir()
        assert (session.data_dir / "tunebag.sqlite").is_file()
    finally:
        stop_shell_host(session)


def test_device_id_stable_across_restart(tmp_path: Path) -> None:
    first = _start(tmp_path)
    device_id = first.api.device_id
    data_dir = first.data_dir
    stop_shell_host(first)

    second = start_shell_host(
        name="shell-test",
        data_dir=data_dir,
        source=FakeSource(),
        origin_fetch=True,
        peer_host="127.0.0.1",
        peer_port=0,
    )
    try:
        assert second.api.device_id == device_id
    finally:
        stop_shell_host(second)


def test_stop_invokes_agent_shutdown(tmp_path: Path) -> None:
    session = _start(tmp_path)
    agent = session.api._agent
    with patch.object(agent, "shutdown", wraps=agent.shutdown) as shutdown:
        stop_shell_host(session)
        shutdown.assert_called_once()


def test_window_close_simulation_keeps_core_usable(tmp_path: Path) -> None:
    """Not calling stop_shell_host models window-close leaving the host alive."""
    source = FakeSource()
    session = _start(tmp_path, source=source)
    url = "https://example.com/shell-host"
    source.bytes_by_url[url] = b"audio:shell"
    mix = session.api.add_mix(
        title="Host Mix",
        url=url,
        duration_seconds=90,
        platform=Platform.SOUNDCLOUD,
        platform_id="shell-host",
        artist_name="DJ Example",
    )
    session.api.rate_mix(mix.id, Stars.FIVE)
    intent = session.api.create_intent(
        "Play",
        seed=1,
        device_hours=[(session.api.device_id, 3600)],
    )
    session.api.fill_caches()

    result = session.api.playable_path(intent.id, mix.id)
    events = session.api.export_events()

    assert isinstance(result, PlayablePath)
    assert result.path.is_file()
    assert events
    # Deliberately no stop_shell_host — teardown via fixture would leak threads;
    # stop here after assertions so pytest exits cleanly.
    stop_shell_host(session)


def test_bridge_start_is_idempotent(tmp_path: Path) -> None:
    data_dir = tmp_path / "bridge"
    first = bridge_start("bridge-dev", data_dir=str(data_dir))
    second = bridge_start("bridge-dev", data_dir=str(data_dir))
    assert first["deviceId"] == second["deviceId"]
    assert bridge_ping()
    bridge_stop()
    assert not bridge_ping()


def test_bridge_start_defers_cache_fill(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Shell bridge must not kick fill before first Flutter frame."""
    data_dir = tmp_path / "bridge-defer-fill"
    seen: dict[str, object] = {}
    real_start = start_shell_host

    def tracking_start(**kwargs: object):
        seen["kick_fill"] = kwargs.get("kick_fill", True)
        return real_start(**kwargs)

    with patch(
        "tunebag.device_shell_host.start_shell_host",
        side_effect=tracking_start,
    ):
        bridge_start("bridge-defer-fill", data_dir=str(data_dir))
    assert seen.get("kick_fill") is False
    bridge_stop()


def test_ytdlp_cookies_for_shell_kwarg_and_env(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    assert ytdlp_cookies_for_shell() is None
    from_kw = ytdlp_cookies_for_shell(cookies_from_browser="firefox")
    assert from_kw is not None
    assert from_kw.cookiesfrombrowser == ("firefox", None, None, None)
    monkeypatch.setenv("TUNEBAG_COOKIES_FROM_BROWSER", "chrome")
    from_env = ytdlp_cookies_for_shell()
    assert from_env is not None
    assert from_env.cookiesfrombrowser == ("chrome", None, None, None)
    # Explicit kwargs win over env (and ignore the other env key).
    monkeypatch.setenv("TUNEBAG_COOKIES", "/tmp/cookies.txt")
    from_kw_wins = ytdlp_cookies_for_shell(cookies_from_browser="firefox")
    assert from_kw_wins is not None
    assert from_kw_wins.cookiesfrombrowser == ("firefox", None, None, None)
    with pytest.raises(ValueError, match="not both"):
        ytdlp_cookies_for_shell(
            cookies="/tmp/cookies.txt",
            cookies_from_browser="firefox",
        )


def test_bridge_start_forwards_cookies_from_browser(tmp_path: Path) -> None:
    data_dir = tmp_path / "bridge-cookies"
    seen: dict[str, object] = {}
    real_start = start_shell_host

    def tracking_start(**kwargs: object):
        seen["cookies"] = kwargs.get("cookies")
        return real_start(**kwargs)

    with patch(
        "tunebag.device_shell_host.start_shell_host",
        side_effect=tracking_start,
    ):
        bridge_start(
            "bridge-cookies",
            data_dir=str(data_dir),
            cookies_from_browser="firefox",
        )
    try:
        cookies = seen["cookies"]
        assert cookies is not None
        assert getattr(cookies, "cookiesfrombrowser") == (
            "firefox",
            None,
            None,
            None,
        )
    finally:
        bridge_stop()


def test_bridge_start_reads_cookies_from_browser_env(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    monkeypatch.setenv("TUNEBAG_COOKIES_FROM_BROWSER", "firefox")
    data_dir = tmp_path / "bridge-cookies-env"
    seen: dict[str, object] = {}
    real_start = start_shell_host

    def tracking_start(**kwargs: object):
        seen["cookies"] = kwargs.get("cookies")
        return real_start(**kwargs)

    with patch(
        "tunebag.device_shell_host.start_shell_host",
        side_effect=tracking_start,
    ):
        bridge_start("bridge-cookies-env", data_dir=str(data_dir))
    try:
        cookies = seen["cookies"]
        assert cookies is not None
        assert getattr(cookies, "cookiesfrombrowser") == (
            "firefox",
            None,
            None,
            None,
        )
    finally:
        bridge_stop()


def test_bridge_invoke_playback_round_trip(tmp_path: Path) -> None:
    import tunebag.device_shell_host as host

    source = FakeSource()
    session = start_shell_host(
        name="bridge-play",
        data_dir=tmp_path / "bridge-play",
        source=source,
        origin_fetch=True,
        peer_host="127.0.0.1",
        peer_port=0,
    )
    host._active_bridge_session = session
    try:
        url = "https://example.com/bridge-play"
        source.bytes_by_url[url] = b"audio:bridge"
        mix = session.api.add_mix(
            title="Bridge Mix",
            url=url,
            duration_seconds=90,
            platform=Platform.SOUNDCLOUD,
            platform_id="bridge-play",
            artist_name="DJ Example",
        )
        session.api.rate_mix(mix.id, Stars.FIVE)
        intent = session.api.create_intent(
            "Play",
            seed=1,
            device_hours=[(session.api.device_id, 3600)],
        )
        session.api.fill_caches()
        intent_id = str(intent.id)
        playable = bridge_invoke(
            "playablePath",
            {
                "intentId": intent_id,
                "mixId": str(mix.id),
            },
        )
        assert playable["ready"] is True
        bridge_invoke(
            "beginTransport",
            {"intentId": intent_id, "mixId": str(mix.id)},
        )
        bridge_invoke("reportPlayhead", {"positionSeconds": 12.0})
        bridge_invoke("pause", {"positionSeconds": 12.0})
        bridge_invoke("seek", {"positionSeconds": 5.0})
        state = bridge_invoke("playerState", {"intentId": intent_id})
        assert state["current_mix_id"] == str(mix.id)
        assert state["position_seconds"] == 5.0
    finally:
        stop_shell_host(session)
        host._reset_bridge_for_tests()


def test_bridge_player_verbs_mark_played_stop_seek(tmp_path: Path) -> None:
    """Player verbs over the bridge: Mark played advances, Stop idles at 0:00."""
    import tunebag.device_shell_host as host

    source = FakeSource()
    session = start_shell_host(
        name="bridge-player",
        data_dir=tmp_path / "bridge-player",
        source=source,
        origin_fetch=True,
        peer_host="127.0.0.1",
        peer_port=0,
    )
    host._active_bridge_session = session
    try:
        api = session.api
        mixes = []
        for index in range(2):
            url = f"https://example.com/bridge-player-{index}"
            source.bytes_by_url[url] = b"audio"
            mix = api.add_mix(
                title=f"M{index}",
                url=url,
                duration_seconds=90,
                platform=Platform.SOUNDCLOUD,
                platform_id=f"bridge-player-{index}",
                artist_name="DJ Example",
            )
            api.rate_mix(mix.id, Stars.FIVE)
            mixes.append(mix)
        intent = api.create_intent(
            "Play", seed=3, device_hours=[(api.device_id, 7200)]
        )
        api.fill_caches()
        first = str(api.playlog(intent.id)["items"][0]["id"])
        bridge_invoke(
            "beginTransport", {"intentId": str(intent.id), "mixId": first}
        )

        seek = bridge_invoke("seek", {"positionSeconds": 30.0})
        assert seek["positionSeconds"] == 30.0

        # No mixId = Player Mark played: Last heard + Played + next.
        marked = bridge_invoke("markPlayed", {})
        assert marked["mixId"] != first
        state = bridge_invoke("playerState", {"intentId": str(intent.id)})
        assert state["current_mix_id"] == marked["mixId"]
        assert api.catalog.mixes[UUID(first)].played

        bridge_invoke("stop", {})
        state = bridge_invoke("playerState", {"intentId": str(intent.id)})
        assert state["position_seconds"] == 0.0
        assert state["playing"] is False
    finally:
        stop_shell_host(session)
        host._reset_bridge_for_tests()


def test_bridge_invoke_json_matches_bridge_invoke(tmp_path: Path) -> None:
    """Embed/Swift path uses JSON string seam; must match dict bridge_invoke."""
    import json

    data_dir = tmp_path / "bridge-json"
    bridge_start("bridge-json", data_dir=str(data_dir))
    try:
        caps_dict = bridge_invoke("capabilities")
        caps_json = json.loads(bridge_invoke_json("capabilities", "{}"))
        assert caps_json == caps_dict
        assert caps_json == {"origin_fetch": True}
        args = json.dumps({"includePin": True})
        status = json.loads(bridge_invoke_json("pairSessionStatus", args))
        assert "active" in status
    finally:
        bridge_stop()


def test_bridge_start_restricted_sku_origin_fetch_off(tmp_path: Path) -> None:
    data_dir = tmp_path / "bridge-restricted"
    bridge_start("bridge-restricted", data_dir=str(data_dir), origin_fetch=False)
    try:
        caps = bridge_invoke("capabilities")
        assert caps == {"origin_fetch": False}
        headline = bridge_invoke("cacheSupplyHeadline")
        # Lone-device origin headline is never offered when capability is off.
        assert headline["kind"] != "origin"
    finally:
        bridge_stop()


def test_bridge_invoke_peers_and_cache_round_trip(tmp_path: Path) -> None:
    data_dir = tmp_path / "bridge-rc"
    bridge_start("bridge-rc", data_dir=str(data_dir))
    caps = bridge_invoke("capabilities")
    assert caps == {"origin_fetch": True}
    snap = bridge_invoke("cacheSnapshot")
    assert "groups" in snap
    assert "fill_in_progress" in snap
    headline = bridge_invoke("cacheSupplyHeadline")
    assert headline["kind"] in {
        "empty",
        "ready",
        "origin",
        "origin_unavailable",
        "filling",
    }
    peers = bridge_invoke("peersSnapshot")
    assert peers["peers"] == []
    started = bridge_invoke("pairSessionStart")
    assert started.get("pin")
    bridge_stop()


def test_start_does_not_open_companion_ui_listener(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    """Shell host must not construct the cleartext companion UI app."""
    opened: list[object] = []
    import tunebag.web as web_mod

    real_create_ui = web_mod.create_ui_app

    def _track_ui_app(agent: object) -> object:
        opened.append(agent)
        return real_create_ui(agent)

    monkeypatch.setattr(web_mod, "create_ui_app", _track_ui_app)
    session = _start(tmp_path)
    try:
        assert opened == []
    finally:
        stop_shell_host(session)