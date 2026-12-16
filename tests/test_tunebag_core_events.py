"""Rust ``tunebag-core`` Event log vs Python: append, ingest, replay, projection.

Seam: Rust ``CoreSession`` (child ``cargo test`` process, so two SQLite runtimes never
share an interpreter) writes a durable bag -> Python opens / replays / ingests it.

* Python-signed Events (fixed-key fixture and a real ``DeviceAgent``) are verified and
  projected by Rust.
* Rust-signed local Events are verified by Python on replay (``InvalidSignature`` if the
  signed bytes ever drift) and on ``ingest_events``.
* Rust's projected Catalog snapshot equals the one Python rebuilds by full replay of the
  same Event log (volatile wall-clock fields excluded).
"""

from __future__ import annotations

import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
from pathlib import Path
from shutil import which
from typing import Any

import pytest

from tunebag.agent import DeviceAgent
from tunebag.device_shell_host import (
    _reset_bridge_for_tests,
    bridge_invoke,
    bridge_start,
    bridge_stop,
)
from tunebag.domain import Platform, Stars
from tunebag.events import Event
from tunebag.pairing import pairing_payload as build_pairing_payload
from tunebag.projection import dump_catalog_snapshot
from tunebag_core_event_fixtures import FIXTURE_PATH, build_fixture, render

REPO_ROOT = Path(__file__).resolve().parents[1]
RUST_NAME = "rust-event-log"

needs_cargo = pytest.mark.skipif(which("cargo") is None, reason="cargo not on PATH")

_VOLATILE = {
    "artists": "added_at",
    "mixes": "added_at",
    "intents": "created_at",
    "sequences": "built_at",
    "pending_sequences": "built_at",
    "devices": "paired_at",
}
_SET_KEYS = (
    "deleted_artists",
    "rejected_mix_ids",
    "played_mix_ids",
    "skipped_mix_ids",
    "unpaired_device_ids",
)


@pytest.fixture(autouse=True)
def _isolate_python_bridge(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("TUNEBAG_SHELL_SKIP_BACKGROUND", "1")
    _reset_bridge_for_tests()
    yield
    _reset_bridge_for_tests()


# --- helpers -----------------------------------------------------------------------------


def _normalize_snapshot(blob: bytes) -> dict[str, Any]:
    """Drop wall-clock fields Python/Rust stamp at apply time; canonicalize the rest."""
    raw = json.loads(blob)
    # Rust Journal ingest watermarks live in its snapshot only; Python dedupes by event id.
    raw.pop("author_seq", None)
    for section, field in _VOLATILE.items():
        for row in raw[section].values():
            row.pop(field, None)
    for key in _SET_KEYS:
        raw[key] = sorted(raw[key])

    def canon(value: Any) -> Any:
        if isinstance(value, str) and re.fullmatch(r"\d{4}-\d\d-\d\dT[\d:.]+Z", value):
            return value[:-1] + "+00:00"
        if isinstance(value, list):
            return [canon(v) for v in value]
        if isinstance(value, dict):
            return {k: canon(v) for k, v in value.items()}
        return value

    return canon(raw)


def _snapshot_blob(bag: Path) -> bytes:
    conn = sqlite3.connect(str(bag / "tunebag.sqlite"))
    try:
        return bytes(conn.execute("SELECT blob FROM catalog_snapshot WHERE id = 1").fetchone()[0])
    finally:
        conn.close()


def _meta(bag: Path) -> dict[str, str]:
    conn = sqlite3.connect(str(bag / "tunebag.sqlite"))
    try:
        return dict(conn.execute("SELECT key, value FROM meta"))
    finally:
        conn.close()


def _run_rust(tmp_path: Path, spec: dict[str, Any]) -> tuple[Path, dict[str, Any]]:
    bag = tmp_path / "rust-bag"
    spec_path = tmp_path / "spec.json"
    out = tmp_path / "rust_out.json"
    spec_path.write_text(json.dumps(spec))
    env = os.environ.copy()
    env.update(
        TUNEBAG_EVENT_LOG_IN=str(spec_path), TUNEBAG_EVENT_LOG_BAG=str(bag), TUNEBAG_EVENT_LOG_OUT=str(out)
    )
    proc = subprocess.run(
        ["cargo", "test", "-p", "tunebag-core", "--test", "event_log_interop_export"],
        cwd=REPO_ROOT,
        env=env,
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        sys.stderr.write(proc.stdout)
        sys.stderr.write(proc.stderr)
    assert proc.returncode == 0, "rust Event log export failed"
    return bag, json.loads(out.read_text())


def _python_replay_snapshot(
    bag: Path, dest: Path
) -> tuple[bytes, list[dict[str, Any]], dict[str, Any]]:
    """Python full replay (verifying every signature) of a copy of the Rust bag."""
    shutil.copytree(bag, dest)
    conn = sqlite3.connect(str(dest / "tunebag.sqlite"))
    conn.execute("DELETE FROM catalog_snapshot")
    conn.execute("DELETE FROM meta WHERE key IN ('projection_version', 'snapshot_tip_rowid')")
    conn.commit()
    conn.close()
    bridge_start(RUST_NAME, data_dir=str(dest))  # raises InvalidSignature on any drift
    try:
        python_intents = bridge_invoke("intents", {})
        python_peers = bridge_invoke("peersSnapshot", {})
    finally:
        bridge_stop()
    return _snapshot_blob(dest), python_intents, python_peers


def _by_id(rows: list[dict[str, Any]]) -> list[dict[str, Any]]:
    return sorted(rows, key=lambda r: r["id"])


def _rust_events(bag: Path) -> list[Event]:
    conn = sqlite3.connect(str(bag / "tunebag.sqlite"))
    try:
        rows = conn.execute("SELECT payload_json FROM events ORDER BY rowid").fetchall()
    finally:
        conn.close()
    return [Event.model_validate_json(r[0]) for r in rows]


def _fixture_script(ids: dict[str, str], author_b: str) -> list[dict[str, Any]]:
    """Local Events Rust appends after ingest (valid for Python replay)."""
    m1, m2, m3, x = ids["mix_1"], ids["mix_2"], ids["mix_3"], ids["artist_x"]
    local_intent = "11111111-1111-4111-8111-111111111111"
    dist = {"five": 0.3, "four": 0.2, "three": 0.1, "two": 0.05, "one": 0.05, "unrated": 0.3}
    return [
        {
            "type": "artist_added",
            "payload": {
                "id": "22222222-2222-4222-8222-222222222222",
                "platform": "youtube",
                "platform_id": "björk",
                "name": "Björk ✦ \\ \"quoted\"",
                "url": "https://youtube.com/@bjork",
            },
        },
        {
            "type": "mix_added",
            "payload": {
                "id": "33333333-3333-4333-8333-333333333333",
                "artist_id": "22222222-2222-4222-8222-222222222222",
                "platform": "youtube",
                "platform_id": "vespertine",
                "title": "Vespertine — live ☾ 𝄞",
                "url": "https://youtu.be/vespertine",
                "duration_seconds": 3000,
                "size_bytes": 5,
            },
        },
        {
            "type": "intent_upserted",
            "payload": {
                "id": local_intent,
                "name": "Rust ✓ local",
                "tags": ["Focus"],
                "artist_ids": [x],
                "platforms": ["youtube", "soundcloud"],
                "distribution": dist,
                "device_hours": [
                    {"device_id": "$LOCAL", "budget_seconds": 5400, "expires_at": None}
                ],
                "seed": 99,
            },
        },
        {"type": "mix_rated", "payload": {"mix_id": m1, "stars": 5}},
        {"type": "mix_rated", "payload": {"mix_id": m3, "stars": 1}},
        {"type": "mix_tag_added", "payload": {"mix_id": m2, "tag": "Ice Cold"}},
        {"type": "mix_tagged", "payload": {"mix_id": m3, "tags": ["b", "A", "a"]}},
        {"type": "mix_unrejected", "payload": {"mix_id": m1}},
        {"type": "mix_rejected", "payload": {"mix_id": m3}},
        {"type": "played", "payload": {"mix_id": m3}},
        {"type": "skipped", "payload": {"mix_id": m1, "intent_id": local_intent}},
        {"type": "played", "payload": {"mix_id": m2, "intent_id": local_intent}},
        {"type": "past_cleared", "payload": {"mix_id": m2}},
        {"type": "last_heard", "payload": {"mix_id": m2}},
        # Float repr edge cases must serialize exactly as Python signs them.
        {"type": "playhead", "payload": {"mix_id": m2, "position_seconds": 3.25}},
        {"type": "playhead", "payload": {"mix_id": m2, "position_seconds": 1e-05}},
        {"type": "playhead", "payload": {"mix_id": m3, "position_seconds": 1.2345678901234568e17}},
        {
            "type": "sequence_built",
            "payload": {
                "intent_id": local_intent,
                "entries": [
                    {"mix_id": m2, "position": 0, "bucket": "unrated"},
                    {"mix_id": m1, "position": 1, "bucket": "5"},
                ],
            },
        },
        {
            "type": "assignment_set",
            "payload": {
                "intent_id": local_intent,
                "device_id": "$LOCAL",
                "mix_ids": [m2, m1],
                "budget_seconds": 5400,
            },
        },
        {
            "type": "assignment_cleared",
            "payload": {"intent_id": ids["intent_1"], "device_id": "$LOCAL"},
        },
        {"type": "focused_intent_set", "payload": {"intent_id": local_intent}},
        {"type": "current_release_set", "payload": {"mix_id": m2}},
        {"type": "listening_mode_set", "payload": {"mode": "playing"}},
        {"type": "device_unpaired", "payload": {"id": author_b}},
    ]


def _real_python_peer(data_dir: Path) -> tuple[DeviceAgent, Any]:
    """A real DeviceAgent whose product code emitted the Events (Explore, Release, annotate)."""
    peer = DeviceAgent("py-peer", data_dir=data_dir, origin_fetch=False)
    peer.seed_default_intents_if_empty()
    first = peer.add_mix(
        title="Gold ✦ Hour",
        url="https://soundcloud.com/a/gold",
        duration_seconds=3600,
        platform=Platform.SOUNDCLOUD,
        platform_id="gold",
        artist_name="Äpfel",
        size_bytes=1234,
    )
    peer.rate_mix(first.id, Stars.FOUR)
    peer.add_mix_tag(first.id, "Ambient")
    peer.tag_mix(first.id, ["ambient", "Late Night"])
    return peer, first


# --- tests -------------------------------------------------------------------------------


def test_python_signed_fixture_file_is_current() -> None:
    assert FIXTURE_PATH.read_text(encoding="utf-8") == render(), (
        "fixture drifted: run `python tests/tunebag_core_event_fixtures.py`"
    )


@needs_cargo
def test_rust_projection_and_signatures_match_python_replay_of_fixture_bag(
    tmp_path: Path,
) -> None:
    fx = build_fixture()
    spec = {
        "name": RUST_NAME,
        "authors": fx["authors"],
        "events": fx["events"],
        "local_script": _fixture_script(fx["ids"], fx["authors"][1]["id"]),
    }
    bag, rust = _run_rust(tmp_path, spec)
    assert rust["_applied"] == len(fx["events"])

    py_blob, py_intents, py_peers = _python_replay_snapshot(bag, tmp_path / "py-copy")

    rust_state = _normalize_snapshot(_snapshot_blob(bag))
    py_state = _normalize_snapshot(py_blob)
    assert rust_state == py_state
    # Non-trivial: the compared state has real content, not two empty projections.
    assert len(rust_state["mixes"]) >= 3 and len(rust_state["intents"]) == 3  # + seeded Explore
    assert rust_state["unpaired_device_ids"] == [fx["authors"][1]["id"]]
    assert list(rust_state["past_source_intents"].values()) != []  # mesh past rows carry intent

    assert _by_id(rust["intents"]) == _by_id(py_intents)
    assert _by_id(rust["peersSnapshot"]["peers"]) == _by_id(py_peers["peers"])


@needs_cargo
def test_rust_ingests_real_python_device_events_and_python_replays_result(
    tmp_path: Path,
) -> None:
    peer, first = _real_python_peer(tmp_path / "py-peer-bag")
    events = [json.loads(e.model_dump_json()) for e in peer.export_events()]
    assert len(events) >= 6  # real product Events: explore intent + assignment + mix + ...

    spec = {
        "name": RUST_NAME,
        "authors": [
            {
                "id": str(peer.device_id),
                "name": "py-peer",
                "public_key_pem": peer.public_key_pem,
            }
        ],
        "events": events,
        "local_script": [
            {"type": "mix_rated", "payload": {"mix_id": str(first.id), "stars": 2}},
            {"type": "mix_tag_removed", "payload": {"mix_id": str(first.id), "tag": "late night"}},
        ],
    }
    bag, rust = _run_rust(tmp_path, spec)
    assert rust["_applied"] == len(events)

    py_blob, py_intents, _ = _python_replay_snapshot(bag, tmp_path / "py-copy")
    rust_state = _normalize_snapshot(_snapshot_blob(bag))
    assert rust_state == _normalize_snapshot(py_blob)
    assert [i["name"] for i in rust["intents"]] == ["Explore"]
    assert _by_id(rust["intents"]) == _by_id(py_intents)
    mix = rust_state["mixes"][str(first.id)]
    assert mix["stars"] == 2  # the later local rating won
    assert mix["tags"] == ["ambient"]


@needs_cargo
def test_python_peer_verifies_and_ingests_rust_authored_events(tmp_path: Path) -> None:
    fx = build_fixture()
    spec = {
        "name": RUST_NAME,
        "authors": fx["authors"],
        "events": fx["events"],
        "local_script": _fixture_script(fx["ids"], fx["authors"][1]["id"]),
    }
    bag, _ = _run_rust(tmp_path, spec)
    meta = _meta(bag)

    py = DeviceAgent("py-peer", data_dir=tmp_path / "py-peer-bag")
    py.pair(
        build_pairing_payload(
            RUST_NAME,
            meta["public_key_pem"],
            device_id=meta["device_id"],
            priority=100,
            tls_cert_pem=meta["tls_cert_pem"],
        )
    )
    # Rust's log: its device_paired Events, Python-authored Events, then Rust-signed
    # local Events. Python verifies the Rust signatures (live ingest, not replay).
    # ``rebuild=False``: skip Python's maintenance (it would append its own Sequence /
    # Assignment Events in reaction), so only the projection of Rust's log is compared.
    py.ingest_events(_rust_events(bag), rebuild=False)

    py_state = _normalize_snapshot(dump_catalog_snapshot(py.catalog))
    rust_state = _normalize_snapshot(_snapshot_blob(bag))
    for state in (py_state, rust_state):
        state.pop("devices")
        state.pop("local_device_id")
    assert py_state == rust_state


@needs_cargo
def test_rust_loads_python_written_snapshot_instead_of_replaying(tmp_path: Path) -> None:
    peer, _ = _real_python_peer(tmp_path / "py-peer-bag")
    bag = tmp_path / "copy"
    shutil.copytree(tmp_path / "py-peer-bag", bag)
    original = _normalize_snapshot(_snapshot_blob(bag))
    assert original["mixes"] and original["intents"]  # real, non-empty Python snapshot

    # A marker only a snapshot load can preserve (a replay would not regenerate it).
    marker = "zz\x1fsnapshot-marker"
    conn = sqlite3.connect(str(bag / "tunebag.sqlite"))
    blob = json.loads(conn.execute("SELECT blob FROM catalog_snapshot").fetchone()[0])
    blob["merge_wins"][marker] = [
        "2026-01-01T00:00:00",
        "00000000-0000-4000-8000-000000000001",
        1,
        "00000000-0000-4000-8000-000000000002",
    ]
    conn.execute(
        "UPDATE catalog_snapshot SET blob = ?",
        (json.dumps(blob, separators=(",", ":"), sort_keys=True).encode(),),
    )
    conn.commit()
    conn.close()

    env = os.environ.copy()
    env.update(
        TUNEBAG_FRESH_BAG_DIR=str(bag), TUNEBAG_FRESH_BAG_OUT=str(tmp_path / "rust_out.json")
    )
    proc = subprocess.run(
        ["cargo", "test", "-p", "tunebag-core", "--test", "fresh_bag_export"],
        cwd=REPO_ROOT,
        env=env,
        capture_output=True,
        text=True,
    )
    assert proc.returncode == 0, proc.stdout + proc.stderr
    rust_intents = json.loads((tmp_path / "rust_out.json").read_text())["intents"]
    assert [i["name"] for i in rust_intents] == ["Explore"]

    after = _normalize_snapshot(_snapshot_blob(bag))
    assert after["merge_wins"].pop(marker) is not None
    for state in (after, original):  # the export driver starts with its own Device name
        for device in state["devices"].values():
            device.pop("name")
    assert after == original  # Rust parsed and re-emitted every Python-written row
