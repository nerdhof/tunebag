"""Rust ``tunebag-core`` Shell curates a Peer-filled bag (ticket 08).

Seam: the Device core API the Flutter Shell calls (``mixRate`` / ``mixTag`` / ``mixUntag`` /
``mixReject`` / ``mixUnreject`` / ``intentSequenceDrop`` through
``tunebag_core_bridge_invoke_json``) on a Rust Shell in its own process, against a live Python
``DeviceAgent`` behind the real Peer HTTPS listener.

Proven against Python itself, not against Rust's own expectations: after the Python Peer syncs,
its Catalog shows the Rate, the Tags, the Reject (and its Un-reject), and the Sequence Rust
wrote for Drop (the Release re-queued by fillup, with no durable Drop Event to project).
"""

from __future__ import annotations

import time
from pathlib import Path
from shutil import which
from typing import Any, Callable, Iterator
from uuid import UUID

import pytest

from tunebag.device_shell_host import _reset_bridge_for_tests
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
        entries = [m for g in groups for m in g["mixes"]]
        return len(entries) == MIX_COUNT and all(m["status"] == "cached" for m in entries)

    _wait_for(all_cached, "peer fill of every Mix")
    _wait_for(lambda: not rust.invoke("cacheSnapshot")["fill_in_progress"], "fill done")
    return intent.id, mixes


def _sequence_ids(host: LivePythonPeer, intent_id: UUID) -> list[str]:
    sequence = host.agent.sequence(intent_id)
    assert sequence is not None
    return [str(e.mix_id) for e in sequence.entries]


def test_rust_shell_curation_reaches_the_python_peer_catalog_after_sync(
    rust_shell: RustShell, python_host: LivePythonPeer
) -> None:
    intent_id, _mixes = _filled_rust_bag(rust_shell, python_host)
    a, b, c, d = _sequence_ids(python_host, intent_id)
    rust_id = UUID(rust_shell.device_id)
    rust_shell.notices()  # drain what the sync and fill produced

    # --- Rate + Tag add / remove ----------------------------------------------------------
    assert rust_shell.invoke("mixRate", mixId=a, stars=4) == {
        "ok": True,
        "mix": {"id": a, "stars": 4},
    }
    rust_shell.invoke("mixTag", mixId=a, tag="  Deep House ")
    rust_shell.invoke("mixTag", mixId=b, tag="house")
    rust_shell.invoke("mixUntag", mixId=b, tag="house")
    assert {"mixes", "playlog"} <= set(rust_shell.notices())
    python_host.agent.sync(fill=False)
    py_a = python_host.agent.catalog.mixes[UUID(a)]
    assert (int(py_a.stars), py_a.tags) == (4, ["deep house"])
    assert python_host.agent.catalog.mixes[UUID(b)].tags == []

    # --- Reject: Python sees it and its Sequence / Assignment drop the Release --------------
    rejected = rust_shell.invoke("mixReject", mixId=c)
    assert rejected["mix"]["rejected"] is True
    assert {"mixes", "intents", "cache", "playlog"} <= set(rust_shell.notices())
    python_host.agent.sync(fill=False)
    py_c = python_host.agent.catalog.mixes[UUID(c)]
    assert py_c.rejected is True
    assert py_c.rejected_at is not None
    assert _sequence_ids(python_host, intent_id) == [a, b, d]
    assert [str(m) for m in python_host.agent.assignment(intent_id, rust_id).mix_ids] == [a, b, d]

    # --- Un-reject: the Release is eligible again and the rebuilt queue holds all four -------
    unrejected = rust_shell.invoke("mixUnreject", mixId=c)
    assert unrejected == {"ok": True, "mix": {"id": c, "rejected": False, "rejected_at": None}}
    python_host.agent.sync(fill=False)
    assert python_host.agent.catalog.mixes[UUID(c)].rejected is False
    queued = _sequence_ids(python_host, intent_id)
    assert sorted(queued) == sorted([a, b, c, d])

    # --- Drop: trim + fillup re-queues it at the back (4 Mixes cannot fill 10 h) -----------
    first, second, third, fourth = queued
    dropped = rust_shell.invoke("intentSequenceDrop", intentId=str(intent_id), mixId=second)
    assert dropped["ok"] is True
    assert [e["mix_id"] for e in dropped["entries"]] == [first, third, fourth, second]
    python_host.agent.sync(fill=False)
    assert _sequence_ids(python_host, intent_id) == [first, third, fourth, second]
    assignment = python_host.agent.assignment(intent_id, rust_id)
    assert [str(m) for m in assignment.mix_ids] == [first, third, fourth, second]
    # Drop marks nothing Played / Skipped / Rejected on the Python side.
    py_second = python_host.agent.catalog.mixes[UUID(second)]
    assert (py_second.played, py_second.skipped, py_second.rejected) == (False, False, False)
