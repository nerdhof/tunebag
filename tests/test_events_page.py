"""Newest-first catalog Event page for the Flutter Activity tab."""

from __future__ import annotations

from pathlib import Path
from uuid import uuid4

import pytest

from tunebag.device_shell_host import (
    _reset_bridge_for_tests,
    bridge_invoke,
    bridge_stop,
    start_shell_host,
    stop_shell_host,
)
from tunebag.domain import Platform
from tunebag.durable_store import DB_FILENAME, DurableStore
from tunebag.events import Event, EventType
from tunebag.source import FakeSource


@pytest.fixture(autouse=True)
def _isolate_bridge(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("TUNEBAG_SHELL_SKIP_BACKGROUND", "1")
    _reset_bridge_for_tests()
    yield
    try:
        from tunebag.device_shell_host import bridge_ping

        if bridge_ping():
            bridge_stop()
    except Exception:
        pass
    _reset_bridge_for_tests()


def _store_with_events(tmp_path: Path, n: int, *, playheads: int = 0) -> DurableStore:
    store = DurableStore(tmp_path / DB_FILENAME)
    device_id = uuid4()
    seq = 0
    for i in range(n):
        seq += 1
        store.append_event(
            Event(
                type=EventType.MIX_ADDED,
                device_id=device_id,
                seq=seq,
                payload={
                    "id": str(uuid4()),
                    "artist_id": str(uuid4()),
                    "platform": Platform.SOUNDCLOUD.value,
                    "platform_id": f"m{i}",
                    "title": f"Mix {i}",
                    "url": f"https://example.com/{i}",
                    "duration_seconds": 60,
                },
                signature="sig",
            )
        )
    for i in range(playheads):
        seq += 1
        store.append_event(
            Event(
                type=EventType.PLAYHEAD,
                device_id=device_id,
                seq=seq,
                payload={"mix_id": str(uuid4()), "position_seconds": float(i)},
                signature="sig",
            )
        )
    return store


def test_durable_store_events_newest_pages(tmp_path: Path) -> None:
    store = _store_with_events(tmp_path, 5)
    page1, more = store.events_newest(limit=2)
    assert len(page1) == 2
    assert more is True
    assert page1[0][0] > page1[1][0]
    assert page1[0][1].payload["title"] == "Mix 4"

    page2, more2 = store.events_newest(limit=2, before_rowid=page1[-1][0])
    assert len(page2) == 2
    assert more2 is True
    assert page2[0][0] < page1[-1][0]

    page3, more3 = store.events_newest(limit=2, before_rowid=page2[-1][0])
    assert len(page3) == 1
    assert more3 is False
    store.close()


def test_durable_store_excludes_playhead_by_default_filter(tmp_path: Path) -> None:
    store = _store_with_events(tmp_path, 3, playheads=10)
    page, more = store.events_newest(
        limit=10, exclude_types=frozenset({"playhead"})
    )
    assert len(page) == 3
    assert more is False
    assert all(e.type is EventType.MIX_ADDED for _, e in page)
    store.close()


def test_device_core_events_page_bridge(tmp_path: Path) -> None:
    import tunebag.device_shell_host as host

    source = FakeSource()
    session = start_shell_host(
        name="shell",
        data_dir=tmp_path / "shell",
        source=source,
        origin_fetch=True,
        peer_host="127.0.0.1",
        peer_port=0,
    )
    host._active_bridge_session = session
    api = session.api
    for i in range(5):
        api.add_mix(
            title=f"Track {i}",
            url=f"https://example.com/t{i}",
            duration_seconds=120,
            platform=Platform.SOUNDCLOUD,
            platform_id=f"t{i}",
            artist_name="DJ Page",
        )
    mixes = list(api._agent.catalog.mixes)
    api._agent._append_and_apply(
        EventType.PLAYHEAD,
        {"mix_id": str(mixes[0]), "position_seconds": 1.5},
    )

    first = bridge_invoke("eventsPage", {"limit": 2})
    assert first["has_more"] is True
    assert len(first["entries"]) == 2
    assert all(e["type"] != "playhead" for e in first["entries"])
    assert "summary" in first["entries"][0]
    assert "Track" in first["entries"][0]["summary"]
    assert first["entries"][0]["device_name"]
    assert isinstance(first["entries"][0]["payload"], dict)
    assert first["next_before_rowid"] == first["entries"][-1]["rowid"]

    second = bridge_invoke(
        "eventsPage",
        {"limit": 2, "beforeRowid": first["next_before_rowid"]},
    )
    assert len(second["entries"]) == 2
    assert second["entries"][0]["rowid"] < first["entries"][-1]["rowid"]
    stop_shell_host(session)
