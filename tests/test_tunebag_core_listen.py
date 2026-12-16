"""Rust ``tunebag-core`` Shell listens to a Peer-filled bag (ticket 07).

Seam: the Device core API the Flutter Shell calls (``playlog`` / ``playerState`` /
``beginTransport`` / ``playablePath`` / ``reportPlayhead`` / ``pause`` / ``markPlayed`` /
``reportReleaseEnd`` through ``tunebag_core_bridge_invoke_json``) on a Rust Shell in its own
process, against a live Python ``DeviceAgent`` behind the real Peer HTTPS listener.

Two properties are proven against Python itself, not against Rust's own expectations:

* the Device-owned DTOs have the exact key sets Python's ``DeviceCoreApi`` produces (the Shell
  reads them verbatim), and the upcoming order matches Python's;
* the Events Rust authors for play signals (Playhead, Last heard, Played, and the fillup
  Sequence / Assignment it writes after Played) are accepted and projected by a Python Device
  that pulls them over mTLS.
"""

from __future__ import annotations

import time
from pathlib import Path
from shutil import which
from typing import Any, Callable, Iterator
from uuid import UUID

import pytest

from tunebag.device_core_api import DeviceCoreApi
from tunebag.device_shell_host import _json_ready, _reset_bridge_for_tests
from tunebag.domain import Mix, Platform
from tunebag_core_shell import LivePythonPeer, RustShell, build_shell_driver

pytestmark = pytest.mark.skipif(which("cargo") is None, reason="cargo not on PATH")

LOCAL_LISTENER_ENV = {
    "TUNEBAG_PEER_BIND": "127.0.0.1",
    "TUNEBAG_PEER_HOST": "127.0.0.1",
}

MIX_BYTES = b"peer-mix-bytes" * 1000
MIX_COUNT = 4


@pytest.fixture(autouse=True)
def _isolate_python_bridge(monkeypatch: pytest.MonkeyPatch) -> Iterator[None]:
    monkeypatch.setenv("TUNEBAG_SHELL_SKIP_BACKGROUND", "1")
    _reset_bridge_for_tests()
    yield
    _reset_bridge_for_tests()


@pytest.fixture(scope="module")
def driver() -> Path:
    return build_shell_driver()


@pytest.fixture
def rust_shell(driver: Path, tmp_path: Path) -> Iterator[RustShell]:
    shell = RustShell(
        driver,
        name="rust-shell",
        data_dir=tmp_path / "rust-bag",
        env=LOCAL_LISTENER_ENV,
    )
    yield shell
    shell.stop()


@pytest.fixture
def python_host(tmp_path: Path) -> Iterator[LivePythonPeer]:
    peer = LivePythonPeer("py-host", tmp_path / "py-host-bag")
    yield peer
    peer.stop()


def _wait_for(predicate: Callable[[], Any], what: str, timeout: float = 15.0) -> Any:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(0.1)
    raise AssertionError(f"timed out waiting for {what}")


def _pair(rust: RustShell, host: LivePythonPeer) -> None:
    offer = host.agent.start_pairing_session()["offer"]
    rust.invoke(
        "pairSessionJoin",
        pin=offer["pin"],
        peerUrl=offer["url"],
        sessionId=offer["session_id"],
    )
    assert host.agent.confirm_pairing_session() is None
    assert rust.invoke("pairSessionConfirm")["complete"] is True


def _host_mix(host: LivePythonPeer, n: int) -> Mix:
    return host.agent.add_mix(
        title=f"Set {n}",
        url=f"https://example.com/{n}",
        duration_seconds=1800,
        platform=Platform.SOUNDCLOUD,
        platform_id=f"mix-{n}",
        artist_name="DJ One",
    )


def _filled_rust_bag(
    rust: RustShell, host: LivePythonPeer
) -> tuple[UUID, list[Mix]]:
    """Pair, give the host's Intent hours for both Devices, and pack every Mix into Rust."""
    mixes = [_host_mix(host, n) for n in range(MIX_COUNT)]
    _pair(rust, host)
    intent = host.agent.create_intent(
        "Warmup",
        device_hours=[(UUID(rust.device_id), 36000), (host.agent.device_id, 36000)],
    )
    host.agent.wait_for_fill()
    for mix in mixes:
        host.agent._store_local_file(mix.id, MIX_BYTES)
    rust.invoke("syncCatalog")
    rust.invoke("requestFill")

    def all_cached() -> bool:
        groups = rust.invoke("cacheSnapshot")["groups"]
        # Seeded Explore lists the same Mixes as Warmup; count each Release once.
        entries = {m["id"]: m for g in groups for m in g["mixes"]}
        return len(entries) == MIX_COUNT and all(m["status"] == "cached" for m in entries.values())

    _wait_for(all_cached, "peer fill of every Mix")
    _wait_for(lambda: not rust.invoke("cacheSnapshot")["fill_in_progress"], "fill done")
    return intent.id, mixes


def _python_dtos(host: LivePythonPeer, intent_id: UUID) -> tuple[dict[str, Any], dict[str, Any]]:
    api = DeviceCoreApi(_agent=host.agent)
    return (
        _json_ready(api.playlog(intent_id)),
        _json_ready(api.player_state(intent_id)),
    )


def test_playlog_and_player_dtos_match_the_python_device_core_shapes(
    rust_shell: RustShell, python_host: LivePythonPeer
) -> None:
    intent_id, mixes = _filled_rust_bag(rust_shell, python_host)

    log = rust_shell.invoke("playlog", intentId=str(intent_id))
    state = rust_shell.invoke("playerState", intentId=str(intent_id))

    py_log, py_state = _python_dtos(python_host, intent_id)
    # Rust adds the mesh Focus field (ADR-0017); the Python companion Playlog is the legacy shape.
    assert set(log) - {"focused_intent_id"} == set(py_log)
    assert set(log["items"][0]) == set(py_log["items"][0])
    assert set(state) - {"focused_intent_id", "listening_mode"} == set(py_state)
    # Same Sequence, same Assignment order: the upcoming rows line up with Python's.
    assert [(i["offset"], i["id"]) for i in log["items"]] == [
        (i["offset"], i["id"]) for i in py_log["items"]
    ]
    assert [i["id"] for i in log["items"]] == [str(m.id) for m in _sequence_order(python_host, intent_id)]
    assert {i["cache_status"] for i in log["items"]} == {"cached"}
    assert all(i["playable"] for i in log["items"])
    assert log["anchor_mix_id"] == log["items"][0]["id"]
    assert state["current_mix_id"] == log["items"][0]["id"]
    assert state["playing"] is False


def _sequence_order(host: LivePythonPeer, intent_id: UUID) -> list[Mix]:
    sequence = host.agent.sequence(intent_id)
    assert sequence is not None
    return [host.agent.catalog.mixes[e.mix_id] for e in sequence.entries]


def test_rust_shell_plays_a_peer_filled_bag_and_python_projects_the_listen_events(
    rust_shell: RustShell, python_host: LivePythonPeer
) -> None:
    intent_id, _mixes = _filled_rust_bag(rust_shell, python_host)
    order = [str(m.id) for m in _sequence_order(python_host, intent_id)]
    first, second, third, fourth = order
    rust_id = UUID(rust_shell.device_id)
    rust_shell.notices()  # drain what the sync and fill produced

    # --- begin + decode handoff -------------------------------------------------------------
    begun = rust_shell.invoke("beginTransport", intentId=str(intent_id), mixId=first)
    assert begun == {"mixId": first}
    playable = rust_shell.invoke("playablePath", intentId=str(intent_id), mixId=first)
    assert playable["ready"] is True
    assert Path(playable["path"]).read_bytes() == MIX_BYTES
    assert {"player", "playlog"} <= set(rust_shell.notices())
    assert rust_shell.invoke("playerState", intentId=str(intent_id))["playing"] is True

    # --- playhead + pause reach the Python Device as a Playhead -----------------------------
    assert rust_shell.invoke("reportPlayhead", positionSeconds=33.5) == {"positionSeconds": 33.5}
    assert rust_shell.invoke("pause", positionSeconds=34.0) == {"ok": True}
    paused = rust_shell.invoke("playerState", intentId=str(intent_id))
    assert (paused["playing"], paused["position_seconds"]) == (False, 34.0)
    python_host.agent.sync(fill=False)
    head = python_host.agent.catalog.playheads[UUID(first)]
    assert (head.position_seconds, head.device_id) == (34.0, rust_id)

    # --- Mark played: Last heard + Played + next, fillup Events accepted by Python ----------
    rust_shell.invoke("beginTransport", intentId=str(intent_id), mixId=first)
    marked = rust_shell.invoke("markPlayed", intentId=str(intent_id))
    assert marked["mixId"] == second
    assert marked["playing"] is True
    state = rust_shell.invoke("playerState", intentId=str(intent_id))
    assert (state["playing"], state["current_mix_id"], state["position_seconds"]) == (True, second, 0.0)
    log = rust_shell.invoke("playlog", intentId=str(intent_id))
    # Mesh Playlog (ADR-0017): the Played Release is a past row (-1, Last heard) and Current is
    # offset 0; upcoming is the Focused Sequence minus Current. Fillup may re-queue the Played
    # Release at the back (4 Mixes fit the 10 h budget); it never shows twice in the window.
    rows = [(i["offset"], i["id"]) for i in log["items"]]
    assert rows[:4] == [(-1, first), (0, second), (1, third), (2, fourth)], rows
    assert log["items"][0]["past_kind"] == "played"
    assert log["items"][0]["last_heard_at"] is not None

    python_host.agent.sync(fill=False)
    py_first = python_host.agent.catalog.mixes[UUID(first)]
    assert py_first.played is True
    assert py_first.last_heard_at is not None
    # The Sequence / Assignment Rust wrote after Played won the merge on the Python Device.
    assert [str(e.mix_id) for e in python_host.agent.sequence(intent_id).entries] == [
        second,
        third,
        fourth,
        first,
    ]
    assignment = python_host.agent.assignment(intent_id, rust_id)
    assert [str(m) for m in assignment.mix_ids] == [second, third, fourth, first]

    # --- natural end continues to the next Release and marks the finished one Played -------
    end = rust_shell.invoke("reportReleaseEnd")
    assert end == {"outcome": "release_continue", "mixId": third, "positionSeconds": 0.0}
    python_host.agent.sync(fill=False)
    assert python_host.agent.catalog.mixes[UUID(second)].played is True
    assert rust_shell.invoke("playerState", intentId=str(intent_id))["current_mix_id"] == third

    # --- Skip is immediate and sticky (mesh listening 04): the Python Peer sees it on sync ---
    skipped = rust_shell.invoke("skip", intentId=str(intent_id))
    assert skipped["mixId"] == fourth
    python_host.agent.sync(fill=False)
    assert python_host.agent.catalog.mixes[UUID(third)].skipped is True
    assert python_host.agent.catalog.mixes[UUID(third)].played is False
