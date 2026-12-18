"""Device core API: catalog, intents, activity façade (ticket 09)."""

from __future__ import annotations

from datetime import datetime, timedelta
from pathlib import Path

import pytest

from tunebag.device_shell_host import (
    _reset_bridge_for_tests,
    bridge_invoke,
    bridge_stop,
    start_shell_host,
    stop_shell_host,
)
from tunebag.domain import Platform
from tunebag.source import FakeSource


class FakeClock:
    def __init__(self, start: datetime | None = None) -> None:
        self._now = start or datetime(2024, 6, 1, 12, 0, 0)

    def __call__(self) -> datetime:
        return self._now

    def advance(self, seconds: float) -> None:
        self._now += timedelta(seconds=seconds)


@pytest.fixture(autouse=True)
def _isolate_bridge(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("TUNEBAG_SHELL_SKIP_BACKGROUND", "1")
    _reset_bridge_for_tests()
    yield
    if bridge_invoke.__module__:
        try:
            from tunebag.device_shell_host import bridge_ping

            if bridge_ping():
                bridge_stop()
        except Exception:
            pass
    _reset_bridge_for_tests()


def _shell(tmp_path: Path, source: FakeSource | None = None):
    import tunebag.device_shell_host as host

    source = source or FakeSource()
    session = start_shell_host(
        name="shell",
        data_dir=tmp_path / "shell",
        source=source,
        origin_fetch=True,
        peer_host="127.0.0.1",
        peer_port=0,
    )
    host._active_bridge_session = session
    return session


def test_mixes_snapshot_and_annotate_round_trip(tmp_path: Path) -> None:
    source = FakeSource()
    session = _shell(tmp_path, source)
    api = session.api
    url = "https://example.com/track"
    source.bytes_by_url[url] = b"audio"
    mix = api.add_mix(
        title="Track",
        url=url,
        duration_seconds=120,
        platform=Platform.SOUNDCLOUD,
        platform_id="t1",
        artist_name="DJ",
    )
    api.create_intent(
        "Play",
        seed=1,
        device_hours=[(api.device_id, 3600)],
    )

    snap = api.mixes_snapshot()
    assert len(snap["mixes"]) == 1
    assert snap["available_tags"] == []
    row = snap["mixes"][0]
    assert row["id"] == str(mix.id)
    assert row["stars"] is None

    rated = bridge_invoke("mixRate", {"mixId": str(mix.id), "stars": 4})
    assert rated["mix"]["stars"] == 4

    rejected = bridge_invoke("mixReject", {"mixId": str(mix.id)})
    assert rejected["mix"]["rejected"] is True
    assert rejected["mix"]["rejected_at"] is not None

    bridge_invoke("mixUnreject", {"mixId": str(mix.id)})
    tagged = bridge_invoke("mixTag", {"mixId": str(mix.id), "tag": "house"})
    assert "house" in tagged["mix"]["tags"]
    assert api.mixes_snapshot()["available_tags"] == ["house"]
    stop_shell_host(session)


def test_intents_snapshot_crud_and_hours(tmp_path: Path) -> None:
    session = _shell(tmp_path)
    api = session.api
    created = bridge_invoke(
        "intentCreate",
        {
            "name": "Commute",
            "seed": 7,
            "deviceHours": [
                {"deviceId": str(api.device_id), "budgetSeconds": 1800},
            ],
        },
    )
    intent_id = created["intent"]["id"]

    full = bridge_invoke("intentsSnapshot")
    assert "devices" in full
    assert any(d["id"] == str(api.device_id) for d in full["devices"])
    commute = next(i for i in full["intents"] if i["id"] == intent_id)
    assert commute["name"] == "Commute"
    assert commute["seed"] == 7
    assert "coverage" in commute
    assert isinstance(commute["coverage"], list)
    cov = commute["coverage"]
    assert len(cov) == 1
    assert cov[0]["device_id"] == str(api.device_id)
    assert cov[0]["mix_count"] == 0
    assert cov[0]["assigned_seconds"] == 0

    bridge_invoke(
        "intentUpdate",
        {"intentId": intent_id, "name": "Evening", "tags": ["chill"]},
    )
    updated = bridge_invoke("intentsSnapshot")
    evening = next(i for i in updated["intents"] if i["id"] == intent_id)
    assert evening["name"] == "Evening"
    assert evening["tags"] == ["chill"]

    hours = bridge_invoke(
        "intentSetHours",
        {
            "intentId": intent_id,
            "deviceId": str(api.device_id),
            "budgetSeconds": 7200,
        },
    )
    assert hours["intent"]["device_hours"][0]["budget_seconds"] == 7200

    bridge_invoke("intentDelete", {"intentId": intent_id})
    remaining = bridge_invoke("intentsSnapshot")["intents"]
    assert all(i["id"] != intent_id for i in remaining)
    stop_shell_host(session)


def test_matching_intents_and_sequence_queue(tmp_path: Path) -> None:
    source = FakeSource()
    session = _shell(tmp_path, source)
    api = session.api
    url = "https://example.com/q"
    source.bytes_by_url[url] = b"x"
    mix = api.add_mix(
        title="Q",
        url=url,
        duration_seconds=60,
        platform=Platform.SOUNDCLOUD,
        platform_id="q",
        artist_name="A",
    )
    created = bridge_invoke(
        "intentCreate",
        {
            "name": "Bag",
            "seed": 1,
            "deviceHours": [
                {"deviceId": str(api.device_id), "budgetSeconds": 3600},
            ],
        },
    )
    intent_id = created["intent"]["id"]
    matches = bridge_invoke("mixMatchingIntents", {"mixId": str(mix.id)})
    assert any(i["id"] == intent_id for i in matches["intents"])

    bridge_invoke(
        "intentSequenceQueue",
        {"intentId": intent_id, "mixId": str(mix.id), "position": "front"},
    )
    seq = bridge_invoke("intentSequence", {"intentId": intent_id})
    assert seq["entries"][0]["mix_id"] == str(mix.id)
    stop_shell_host(session)


def test_activity_snapshot_after_fill(tmp_path: Path) -> None:
    source = FakeSource()
    session = _shell(tmp_path, source)
    api = session.api
    url = "https://example.com/fill"
    source.bytes_by_url[url] = b"bytes"
    api.add_mix(
        title="Fill me",
        url=url,
        duration_seconds=30,
        platform=Platform.SOUNDCLOUD,
        platform_id="fill",
        artist_name="X",
    )
    api.create_intent(
        "Play",
        seed=2,
        device_hours=[(api.device_id, 3600)],
    )
    api.fill_caches()
    api.wait_for_fill()

    entries = bridge_invoke("activitySnapshot")["entries"]
    assert isinstance(entries, list)
    assert len(entries) >= 1
    stop_shell_host(session)