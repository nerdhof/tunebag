"""Two-bag green proof: fresh Rust Shell bag <-> live Python Device (ticket 09).

This is the scripted gate for flipping the packaged macOS default to the Rust Device core
(ADR-0014). It walks the whole green loop in one story, through the same C ABI a Flutter host
calls (``shell_driver``), against a real Python ``DeviceAgent`` behind the real Peer HTTPS
listener:

    fresh Rust bag -> pair -> Sync -> peer fill -> Playlog listen -> annotate
    (+ the section notices the Shell's ViewNoticeBus would have received, and a restart)

The per-step seams are covered in depth by ``test_tunebag_core_{fresh_bag,pairing,sync,
cache_fill,listen,annotate}.py``; this file only proves they compose on one bag, with live
Peers / Cache / Playlog notices at each hop, and that Python sees the Rust Shell's Events.
What it cannot prove (real GUI, audio decode, packaging) is the human checklist in
``.scratch/rust-core-green-slice/issues/09-two-bag-proof-macos-flip.md``.
"""

from __future__ import annotations

import time
from pathlib import Path
from shutil import which
from typing import Any, Callable, Iterator
from uuid import UUID

import pytest

from tunebag.device_shell_host import _reset_bridge_for_tests
from tunebag.domain import Platform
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


def _wait_for(predicate: Callable[[], Any], what: str, timeout: float = 15.0) -> Any:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(0.1)
    raise AssertionError(f"timed out waiting for {what}")


def _cached_mix_ids(rust: RustShell) -> set[str]:
    groups = rust.invoke("cacheSnapshot")["groups"]
    return {m["id"] for g in groups for m in g["mixes"] if m["status"] == "cached"}


def test_fresh_rust_bag_pairs_syncs_fills_listens_and_annotates_against_python(
    driver: Path, tmp_path: Path
) -> None:
    host = LivePythonPeer("py-host", tmp_path / "py-host-bag")
    rust_dir = tmp_path / "rust-bag"
    assert not rust_dir.exists()  # a truly fresh bag: Rust mints identity itself
    rust = RustShell(driver, name="rust-shell", data_dir=rust_dir, env=LOCAL_LISTENER_ENV)
    try:
        # --- 0. fresh bag: Explore seeded, no Releases, no Peers ---------------------------
        explore_id = "00000000-0000-4000-8000-000000000001"
        assert rust.invoke("intents") == [{"id": explore_id, "name": "Explore"}]
        assert rust.invoke("peersSnapshot")["peers"] == []
        groups = rust.invoke("cacheSnapshot")["groups"]
        assert [g["id"] for g in groups] == [explore_id]
        assert groups[0]["mixes"] == []
        assert (rust_dir / "tunebag.sqlite").is_file()
        rust_id = UUID(rust.device_id)
        rust.notices()

        # --- 1. pair: Rust guest joins the Python host; trust Events on both sides -----------
        offer = host.agent.start_pairing_session()["offer"]
        rust.invoke(
            "pairSessionJoin",
            pin=offer["pin"],
            peerUrl=offer["url"],
            sessionId=offer["session_id"],
        )
        assert host.agent.confirm_pairing_session() is None
        assert rust.invoke("pairSessionConfirm")["complete"] is True
        assert {"peers", "pairing_session"} <= set(rust.notices())
        peers = rust.invoke("peersSnapshot")["peers"]
        assert [(p["id"], p["name"]) for p in peers] == [(str(host.agent.device_id), "py-host")]
        host.agent.sync(fill=False)  # host pulls the Rust Shell's device_paired
        assert rust_id in host.agent.catalog.devices

        # --- 2. Sync: the host's Catalog and Warmup Intent join Explore on the Rust bag -----
        mixes = [
            host.agent.add_mix(
                title=f"Set {n}",
                url=f"https://example.com/{n}",
                duration_seconds=1800,
                platform=Platform.SOUNDCLOUD,
                platform_id=f"mix-{n}",
                artist_name="DJ One",
            )
            for n in range(MIX_COUNT)
        ]
        intent = host.agent.create_intent(
            "Warmup",
            device_hours=[(rust_id, 36000), (host.agent.device_id, 36000)],
        )
        host.agent.wait_for_fill()
        for mix in mixes:
            host.agent._store_local_file(mix.id, MIX_BYTES)

        synced = rust.invoke("syncCatalog")
        assert synced["ok"] is True
        assert [(p["name"], p["ok"]) for p in synced["peers"]] == [("py-host", True)]
        assert [(i["id"], i["name"]) for i in rust.invoke("intents")] == [
            (explore_id, "Explore"),
            (str(intent.id), "Warmup"),
        ]
        assert {"intents", "cache"} <= set(rust.notices())

        # --- 3. peer fill: every Mix is copied into the Rust Cache (Cache live via notices) --
        rust.invoke("requestFill")
        expected = {str(m.id) for m in mixes}
        _wait_for(lambda: _cached_mix_ids(rust) == expected, "peer fill of every Mix")
        _wait_for(lambda: not rust.invoke("cacheSnapshot")["fill_in_progress"], "fill done")
        assert "cache" in rust.notices()
        assert rust.invoke("cacheSupplyHeadline")["kind"] == "ready"

        # --- 4. Playlog listen ----------------------------------------------------------------
        log = rust.invoke("playlog", intentId=str(intent.id))
        order = [i["id"] for i in log["items"]]
        assert sorted(order) == sorted(expected)
        assert all(i["playable"] for i in log["items"])
        first, second, third, fourth = order
        rust.notices()

        # Focus intent (mesh Event) reaches the Python Device without moving Current / mode.
        assert rust.invoke("focusIntent", intentId=str(intent.id)) == {"intentId": str(intent.id)}
        host.agent.sync(fill=False)
        assert host.agent.catalog.focused_intent_id == intent.id
        assert host.agent.catalog.current_release_id is None
        assert host.agent.catalog.listening_mode == "stopped"
        rust.notices()

        assert rust.invoke("beginTransport", intentId=str(intent.id), mixId=first) == {
            "mixId": first
        }
        playable = rust.invoke("playablePath", intentId=str(intent.id), mixId=first)
        assert playable["ready"] is True
        assert Path(playable["path"]).read_bytes() == MIX_BYTES
        assert {"player", "playlog"} <= set(rust.notices())
        assert rust.invoke("reportPlayhead", positionSeconds=12.5) == {"positionSeconds": 12.5}
        marked = rust.invoke("markPlayed", intentId=str(intent.id))
        assert (marked["mixId"], marked["retiredMixId"], marked["playing"]) == (
            second,
            first,
            True,
        )
        assert {"player", "playlog"} <= set(rust.notices())
        host.agent.sync(fill=False)
        py_first = host.agent.catalog.mixes[UUID(first)]
        assert py_first.played is True and py_first.last_heard_at is not None
        # One shared Focus / Current / mode story: the advance moved Current to the next Release
        # and the Played past row remembers its source Intent for Previous-restore.
        py_catalog = host.agent.catalog
        assert py_catalog.focused_intent_id == intent.id
        assert py_catalog.current_release_id == UUID(second)
        assert py_catalog.listening_mode == "playing"
        assert py_catalog.past_source_intents[UUID(first)] == intent.id

        # --- 5. annotate: Rate / Tag / Reject / Un-reject / Drop reach the Python Catalog ----
        rust.notices()
        assert rust.invoke("mixRate", mixId=third, stars=5)["mix"] == {"id": third, "stars": 5}
        rust.invoke("mixTag", mixId=third, tag="  Deep House ")
        assert {"mixes", "playlog"} <= set(rust.notices())
        assert rust.invoke("mixReject", mixId=fourth)["mix"]["rejected"] is True
        assert {"mixes", "intents", "cache", "playlog"} <= set(rust.notices())
        assert rust.invoke("mixUnreject", mixId=fourth)["mix"]["rejected"] is False
        rust.notices()
        dropped = rust.invoke("intentSequenceDrop", intentId=str(intent.id), mixId=third)
        assert dropped["ok"] is True
        assert {"intents", "cache", "playlog"} <= set(rust.notices())

        host.agent.sync(fill=False)
        py_third = host.agent.catalog.mixes[UUID(third)]
        assert (int(py_third.stars), py_third.tags) == (5, ["deep house"])
        py_fourth = host.agent.catalog.mixes[UUID(fourth)]
        assert py_fourth.rejected is False  # un-rejected; the reject round-trip converged
        assert host.agent.catalog.mixes[UUID(third)].rejected is False  # Drop never rejects

        # --- 6. the bag survives an app restart (same identity, Catalog, Cache, curation) ----
        rust.stop()
        again = RustShell(driver, name="rust-shell", data_dir=rust_dir, env=LOCAL_LISTENER_ENV)
        try:
            assert again.device_id == rust.device_id
            # Live transport (what is playing) is process state; the Catalog is not. The Playlog
            # window moves with the anchor, so compare curation per Release, not row order.
            after = {
                i["id"]: i for i in again.invoke("playlog", intentId=str(intent.id))["items"]
            }
            assert set(after) == expected
            assert (after[third]["stars"], after[third]["tags"]) == (5, ["deep house"])
            assert after[fourth]["rejected"] is False
            assert _cached_mix_ids(again) == expected
            assert [p["name"] for p in again.invoke("peersSnapshot")["peers"]] == ["py-host"]
        finally:
            again.stop()
    finally:
        rust.stop()
        host.stop()
