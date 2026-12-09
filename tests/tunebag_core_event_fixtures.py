"""Deterministic Python-signed Event fixtures for the Rust ``tunebag-core`` Event spine.

Two foreign authors (A, B) with fixed Ed25519 keys sign Events with the real
``tunebag.agent._event_bytes`` / ``Event`` wire model, so Rust must reproduce the exact
signed bytes (sorted keys, ``ensure_ascii``, ``isoformat``, float ``repr``).

The checked-in JSON is ``crates/tunebag-core/tests/fixtures/python_signed_events.json``.
Regenerate with ``python tests/tunebag_core_event_fixtures.py``; the pytest suite fails
if the file drifts from this generator.
"""

from __future__ import annotations

import base64
import hashlib
import json
import sys
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Any
from uuid import UUID, uuid5

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

REPO_ROOT = Path(__file__).resolve().parents[1]
FIXTURE_PATH = (
    REPO_ROOT / "crates" / "tunebag-core" / "tests" / "fixtures" / "python_signed_events.json"
)

_NS = UUID("6f0f6b0e-3f6c-4c53-9a53-5a1d5c0ffee0")
T0 = datetime(2026, 12, 1, 9, 0, 0)  # naive UTC, like ``datetime.utcnow``


def _id(label: str) -> UUID:
    return uuid5(_NS, label)


def _key(label: str) -> Ed25519PrivateKey:
    return Ed25519PrivateKey.from_private_bytes(hashlib.sha256(label.encode()).digest())


def _public_pem(key: Ed25519PrivateKey) -> str:
    return (
        key.public_key()
        .public_bytes(
            serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo
        )
        .decode()
    )


class _Author:
    def __init__(self, label: str, name: str) -> None:
        self.id = _id(f"device:{label}")
        self.name = name
        self.key = _key(f"author:{label}")
        self.public_key_pem = _public_pem(self.key)
        self.seq = 0

    def as_json(self) -> dict[str, str]:
        return {"id": str(self.id), "name": self.name, "public_key_pem": self.public_key_pem}


def build_fixture() -> dict[str, Any]:
    from tunebag.agent import _event_bytes
    from tunebag.events import Event, EventType

    a = _Author("A", "Author A (python)")
    b = _Author("B", "Author B (python)")
    events: list[dict[str, Any]] = []

    def emit(
        author: _Author,
        label: str,
        etype: EventType,
        payload: dict[str, Any],
        at: datetime,
    ) -> None:
        author.seq += 1
        event = Event(
            id=_id(f"event:{label}"),
            type=etype,
            device_id=author.id,
            created_at=at,
            seq=author.seq,
            payload=payload,
        )
        event.signature = base64.b64encode(author.key.sign(_event_bytes(event))).decode("ascii")
        events.append(json.loads(event.model_dump_json()))

    def at(seconds: float, micros: int = 0) -> datetime:
        return T0 + timedelta(seconds=seconds, microseconds=micros)

    artist_x, artist_y = _id("artist:x"), _id("artist:y")
    m1, m2, m3, m4 = (_id(f"mix:{n}") for n in ("1", "2", "3", "4"))
    i1, i2 = _id("intent:1"), _id("intent:2")
    dist = {"five": 0.3, "four": 0.2, "three": 0.1, "two": 0.05, "one": 0.05, "unrated": 0.3}

    # B rates / tags a Release before A's Catalog adds arrive: pending projection.
    emit(b, "b-rate-m3-early", EventType.MIX_RATED, {"mix_id": str(m3), "stars": 3}, at(1, 250000))

    emit(
        a,
        "a-artist-x",
        EventType.ARTIST_ADDED,
        {
            "id": str(artist_x),
            "platform": "soundcloud",
            "platform_id": "sigur-ros",
            "name": "Sigur Rós ✦ 𝄞",
            "url": "https://soundcloud.com/sigur-ros",
        },
        at(2, 111111),
    )
    emit(
        a,
        "a-mix-1",
        EventType.MIX_ADDED,
        {
            "id": str(m1),
            "artist_id": str(artist_x),
            "platform": "soundcloud",
            "platform_id": "hoppípolla",
            "title": 'Hoppípolla "live" \\ night\tset\n☾',
            "url": "https://soundcloud.com/sigur-ros/hoppipolla",
            "duration_seconds": 3600,
            "size_bytes": 84_000_000,
            "kind": "mix",
        },
        at(3, 5),
    )
    emit(
        a,
        "a-mix-2-album",
        EventType.MIX_ADDED,
        {
            "id": str(m2),
            "artist_id": str(artist_x),
            "platform": "bandcamp",
            "platform_id": "ágætis-byrjun",
            "title": "Ágætis byrjun",
            "url": "https://sigur.bandcamp.com/album/agaetis-byrjun",
            "duration_seconds": 2300,
            "kind": "album",
            "cover_url": "https://f4.bcbits.com/img/a1.jpg",
            "release_year": 1999,
            "tracks": [
                {
                    "platform_id": "svefn-g-englar",
                    "title": "Svefn-g-englar",
                    "url": "https://sigur.bandcamp.com/track/svefn-g-englar",
                    "duration_seconds": 600,
                    "size_bytes": 9_500_000,
                },
                {
                    "platform_id": "starálfur",
                    "title": "Starálfur",
                    "url": "https://sigur.bandcamp.com/track/staralfur",
                    "duration_seconds": 400,
                },
            ],
        },
        at(4),  # zero microseconds: isoformat has no fractional part
    )
    emit(
        a,
        "a-intent-1",
        EventType.INTENT_UPSERTED,
        {
            "id": str(i1),
            "name": "Late ☾ night",
            "tags": ["Chill", " ambient "],
            "artist_ids": [str(artist_x)],
            "platforms": ["soundcloud", "bandcamp"],
            "distribution": dist,
            "device_hours": [
                {
                    "device_id": str(a.id),
                    "budget_seconds": 7200,
                    "expires_at": "2026-12-31T23:00:00",
                }
            ],
            "seed": 42,
        },
        at(5, 1),
    )
    emit(a, "a-rate-m1-4", EventType.MIX_RATED, {"mix_id": str(m1), "stars": 4}, at(6, 500000))
    emit(
        a,
        "a-tag-m1-ambient",
        EventType.MIX_TAG_ADDED,
        {"mix_id": str(m1), "tag": " Ambient "},
        at(7, 100),
    )
    emit(
        a,
        "a-tag-m1-drone",
        EventType.MIX_TAG_ADDED,
        {"mix_id": str(m1), "tag": "drone"},
        at(7, 200),
    )
    emit(
        a,
        "a-playhead-m1",
        EventType.PLAYHEAD,
        {"mix_id": str(m1), "position_seconds": 12.5},
        at(10, 123456),
    )
    emit(
        a,
        "a-playhead-m1-late",
        EventType.PLAYHEAD,
        {"mix_id": str(m1), "position_seconds": 1234.0625},
        at(20),
    )
    emit(a, "a-played-m1", EventType.PLAYED, {"mix_id": str(m1)}, at(21))
    emit(a, "a-skipped-m2", EventType.SKIPPED, {"mix_id": str(m2)}, at(22))
    emit(a, "a-last-heard-m1", EventType.LAST_HEARD, {"mix_id": str(m1)}, at(23, 9))
    emit(
        a,
        "a-sequence-i1",
        EventType.SEQUENCE_BUILT,
        {
            "intent_id": str(i1),
            "entries": [
                {"mix_id": str(m1), "position": 0, "bucket": "4"},
                {"mix_id": str(_id("mix:unknown")), "position": 1, "bucket": "rest"},
                {"mix_id": str(m2), "position": 2, "bucket": "unrated"},
            ],
        },
        at(30),
    )
    emit(
        a,
        "a-assignment-i1",
        EventType.ASSIGNMENT_SET,
        {
            "intent_id": str(i1),
            "device_id": str(a.id),
            "mix_ids": [str(m1), str(m2)],
            "budget_seconds": 7200,
        },
        at(31),
    )
    emit(
        a,
        "a-tagged-m2",
        EventType.MIX_TAGGED,
        {"mix_id": str(m2), "tags": ["Post-Rock", "post-rock", "—", "ice"]},
        at(32),
    )
    # Aware author time (isoformat ends +00:00); unique merge key so it never compares
    # against the naive datetimes above.
    emit(
        a,
        "a-rate-m2-aware",
        EventType.MIX_RATED,
        {"mix_id": str(m2), "stars": 5},
        datetime(2026, 12, 1, 9, 1, 0, 250000, tzinfo=UTC),
    )

    # Cross-author conflicts.
    emit(  # near-window, higher position wins cross-device
        b,
        "b-playhead-m1",
        EventType.PLAYHEAD,
        {"mix_id": str(m1), "position_seconds": 1300.0},
        at(25),
    )
    emit(  # later author time but lower position, other Device, inside the near window: loses
        a,
        "a-playhead-m1-lower",
        EventType.PLAYHEAD,
        {"mix_id": str(m1), "position_seconds": 1100.0},
        at(27),
    )
    emit(  # earlier than A's rating: loses
        b, "b-rate-m1-2", EventType.MIX_RATED, {"mix_id": str(m1), "stars": 2}, at(2)
    )
    emit(  # later than A's tag-add: wins, removes it
        b,
        "b-untag-m1-ambient",
        EventType.MIX_TAG_REMOVED,
        {"mix_id": str(m1), "tag": "ambient"},
        at(40),
    )
    emit(b, "b-reject-m2", EventType.MIX_REJECTED, {"mix_id": str(m2)}, at(41, 7))
    emit(b, "b-unreject-m2", EventType.MIX_UNREJECTED, {"mix_id": str(m2)}, at(42, 8))
    emit(b, "b-reject-m1", EventType.MIX_REJECTED, {"mix_id": str(m1)}, at(43, 9))

    # Pending parked until the Release / Intent exists.
    emit(
        a,
        "a-assignment-i1-late-device",
        EventType.ASSIGNMENT_SET,
        {
            "intent_id": str(i1),
            "device_id": str(b.id),
            "mix_ids": [str(m1)],
            "budget_seconds": 3600,
        },
        at(44),
    )
    emit(
        a,
        "a-mix-3",
        EventType.MIX_ADDED,
        {
            "id": str(m3),
            "artist_id": str(artist_x),
            "platform": "youtube",
            "platform_id": "yt-3",
            "title": "Third",
            "url": "https://youtu.be/3",
            "duration_seconds": 120,
            "size_bytes": 1000,
        },
        at(45),
    )

    # Artist delete cascade: artist Y owns a Release and the only artist of Intent 2.
    emit(
        a,
        "a-artist-y",
        EventType.ARTIST_ADDED,
        {
            "id": str(artist_y),
            "platform": "bandcamp",
            "platform_id": "y",
            "name": "Ÿ",
            "url": "https://y.bandcamp.com",
        },
        at(50),
    )
    emit(
        a,
        "a-mix-4",
        EventType.MIX_ADDED,
        {
            "id": str(m4),
            "artist_id": str(artist_y),
            "platform": "bandcamp",
            "platform_id": "y-1",
            "title": "Y one",
            "url": "https://y.bandcamp.com/album/1",
            "duration_seconds": 100,
        },
        at(51),
    )
    emit(
        a,
        "a-intent-2",
        EventType.INTENT_UPSERTED,
        {
            "id": str(i2),
            "name": "Only Y",
            "tags": [],
            "artist_ids": [str(artist_y)],
            "distribution": dist,
            "device_hours": [],
            "seed": 7,
        },
        at(52),
    )
    emit(a, "a-artist-y-deleted", EventType.ARTIST_DELETED, {"id": str(artist_y)}, at(53))

    return {
        "authors": [a.as_json(), b.as_json()],
        "ids": {
            "artist_x": str(artist_x),
            "mix_1": str(m1),
            "mix_2": str(m2),
            "mix_3": str(m3),
            "mix_4": str(m4),
            "intent_1": str(i1),
            "intent_2": str(i2),
        },
        "events": events,
    }


def render() -> str:
    return json.dumps(build_fixture(), indent=2, ensure_ascii=False, sort_keys=True) + "\n"


if __name__ == "__main__":
    sys.path.insert(0, str(REPO_ROOT / "src"))
    FIXTURE_PATH.parent.mkdir(parents=True, exist_ok=True)
    FIXTURE_PATH.write_text(render(), encoding="utf-8")
    print(f"wrote {FIXTURE_PATH}")
