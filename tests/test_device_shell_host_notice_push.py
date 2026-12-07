"""Shell host bridge: section-id push from ViewNoticeBus (shell-view-hub/02).

Seam under test: ``bridge_subscribe_notices`` — the host→Dart (or test)
subscriber a native EventChannel / embed callback sits on. Payloads are JSON
``{"section": "<id>"}`` only; Catalog data stays on snapshot invokes.
"""

from __future__ import annotations

import json
from pathlib import Path

import pytest

import tunebag.device_shell_host as host
from tunebag.agent import DeviceAgent
from tunebag.device_shell_host import (
    ShellHostSession,
    _reset_bridge_for_tests,
    bridge_invoke,
    bridge_ping,
    bridge_stop,
    bridge_subscribe_notices,
    start_shell_host,
    stop_shell_host,
)
from tunebag.domain import Platform, Stars
from tunebag.player import NullPlayer
from tunebag.source import FakeSource
from tunebag.ui_notices import UIViewSection

_ALL_SECTIONS = {s.value for s in UIViewSection}


@pytest.fixture(autouse=True)
def _no_background_services(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("TUNEBAG_SHELL_SKIP_BACKGROUND", "1")
    _reset_bridge_for_tests()
    yield
    if bridge_ping():
        bridge_stop()
    _reset_bridge_for_tests()


class _Pushed:
    """Collects raw pushed payload strings, as a native subscriber would."""

    def __init__(self) -> None:
        self.raw: list[str] = []

    def __call__(self, payload: str) -> None:
        self.raw.append(payload)

    @property
    def sections(self) -> list[str]:
        return [json.loads(p)["section"] for p in self.raw]


def _bridge_session(tmp_path: Path, name: str = "push") -> tuple[
    ShellHostSession, FakeSource
]:
    source = FakeSource()
    session = start_shell_host(
        name=name,
        data_dir=tmp_path / name,
        source=source,
        origin_fetch=True,
        peer_host="127.0.0.1",
        peer_port=0,
    )
    host._active_bridge_session = session
    return session, source


def _add_mix(session: ShellHostSession, source: FakeSource, key: str):
    url = f"https://example.com/{key}"
    source.bytes_by_url[url] = f"audio:{key}".encode()
    return session.api.add_mix(
        title=key,
        url=url,
        duration_seconds=90,
        platform=Platform.SOUNDCLOUD,
        platform_id=key,
        artist_name="DJ Example",
    )


def test_local_catalog_mutation_pushes_section_ids(tmp_path: Path) -> None:
    session, source = _bridge_session(tmp_path)
    try:
        mix = _add_mix(session, source, "local-rate")
        pushed = _Pushed()
        bridge_subscribe_notices(pushed)

        bridge_invoke("mixRate", {"mixId": str(mix.id), "stars": 5})

        assert "mixes" in pushed.sections
        assert "playlog" in pushed.sections
        assert set(pushed.sections) <= _ALL_SECTIONS
    finally:
        stop_shell_host(session)
        host._reset_bridge_for_tests()


def _foreign_laptop(tmp_path: Path, session: ShellHostSession, source: FakeSource):
    """A paired Peer on the same Source; connected so sync reaches the Shell host."""
    laptop = DeviceAgent(
        "laptop",
        priority=1,
        source=source,
        data_dir=tmp_path / "laptop",
        player=NullPlayer(),
    )
    shell_agent = session.api._agent
    laptop.connect(shell_agent)
    shell_agent.pair(laptop.pairing_payload())
    laptop.wait_for_sync()
    shell_agent.wait_for_sync()
    laptop.disconnect(shell_agent)
    laptop.wait_for_sync()
    shell_agent.wait_for_sync()
    return laptop, shell_agent


def test_peer_ingest_pushes_coalesced_section_ids_through_same_seam(
    tmp_path: Path,
) -> None:
    session, source = _bridge_session(tmp_path, "push-peer")
    try:
        laptop, shell_agent = _foreign_laptop(tmp_path, session, source)
        for key in ("peer-a", "peer-b"):
            url = f"https://example.com/{key}"
            source.bytes_by_url[url] = f"audio:{key}".encode()
            laptop.add_mix(
                title=key,
                url=url,
                duration_seconds=3600,
                platform=Platform.SOUNDCLOUD,
                platform_id=key,
                artist_name="DJ Peer",
            )
        pushed = _Pushed()
        bridge_subscribe_notices(pushed)

        laptop.connect(shell_agent)
        laptop.wait_for_sync()
        shell_agent.wait_for_sync()

        assert len(bridge_invoke("mixesSnapshot")["mixes"]) == 2
        assert pushed.sections.count("mixes") == 1, pushed.sections
        assert set(pushed.sections) <= _ALL_SECTIONS
    finally:
        stop_shell_host(session)
        host._reset_bridge_for_tests()


def test_push_payload_is_section_id_only(tmp_path: Path) -> None:
    session, source = _bridge_session(tmp_path, "push-ids")
    try:
        mix = _add_mix(session, source, "ids-only")
        pushed = _Pushed()
        bridge_subscribe_notices(pushed)

        bridge_invoke("mixRate", {"mixId": str(mix.id), "stars": int(Stars.FIVE)})
        bridge_invoke("mixTag", {"mixId": str(mix.id), "tag": "deep"})

        assert pushed.raw
        for payload in pushed.raw:
            assert set(json.loads(payload)) == {"section"}
            assert "ids-only" not in payload
            assert str(mix.id) not in payload
        assert pushed.sections.count("mixes") == 2  # one per mutation, coalesced
    finally:
        stop_shell_host(session)
        host._reset_bridge_for_tests()


def test_snapshot_and_mutate_invokes_unchanged_by_push(tmp_path: Path) -> None:
    session, source = _bridge_session(tmp_path, "push-invokes")
    try:
        mix = _add_mix(session, source, "invokes")
        bridge_subscribe_notices(_Pushed())

        rated = bridge_invoke("mixRate", {"mixId": str(mix.id), "stars": 4})
        assert rated == {"ok": True, "mix": {"id": str(mix.id), "stars": 4}}
        rows = bridge_invoke("mixesSnapshot")["mixes"]
        assert [r["id"] for r in rows] == [str(mix.id)]
        assert rows[0]["stars"] == 4
    finally:
        stop_shell_host(session)
        host._reset_bridge_for_tests()


def test_unsubscribe_stops_push(tmp_path: Path) -> None:
    session, source = _bridge_session(tmp_path, "push-unsub")
    try:
        mix = _add_mix(session, source, "unsub")
        pushed = _Pushed()
        unsubscribe = bridge_subscribe_notices(pushed)
        unsubscribe()

        bridge_invoke("mixRate", {"mixId": str(mix.id), "stars": 5})

        assert pushed.raw == []
    finally:
        stop_shell_host(session)
        host._reset_bridge_for_tests()


def test_bridge_stop_ends_push(tmp_path: Path) -> None:
    pushed = _Pushed()
    host.bridge_start("push-stop", data_dir=str(tmp_path / "push-stop"))
    session = host._active_bridge_session
    assert session is not None
    agent = session.api._agent
    url = "https://example.com/stop"
    mix = session.api.add_mix(
        title="stop",
        url=url,
        duration_seconds=90,
        platform=Platform.SOUNDCLOUD,
        platform_id="stop",
        artist_name="DJ Example",
    )
    bridge_subscribe_notices(pushed)
    agent.rate_mix(mix.id, Stars.FIVE)
    assert "mixes" in pushed.sections
    seen = len(pushed.raw)
    bridge_stop()

    agent.rate_mix(mix.id, Stars.ONE)

    assert len(pushed.raw) == seen


def test_subscribe_requires_started_bridge() -> None:
    with pytest.raises(RuntimeError, match="not started"):
        bridge_subscribe_notices(_Pushed())


def test_undrained_notice_history_is_bounded() -> None:
    """Shell/companion subscribers never drain; the bus must not grow forever."""
    from tunebag.ui_notices import ViewNoticeBus

    bus = ViewNoticeBus()
    for _ in range(10_000):
        bus.mark(UIViewSection.MIXES)

    drained = bus.drain()
    assert 0 < len(drained) < 10_000
    assert {n.section for n in drained} == {UIViewSection.MIXES}
