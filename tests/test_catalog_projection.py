"""Unit tests for Catalog projection merge (no DeviceAgent / Event log I/O)."""

from __future__ import annotations

from datetime import datetime, timedelta
from uuid import UUID, uuid4

from tunebag.domain import Platform, StarBucket, Stars, new_id
from tunebag.events import Event, EventType
from tunebag.projection import CatalogState, apply, replay


def _event(
    event_type: EventType,
    payload: dict,
    *,
    device_id: UUID,
    created_at: datetime,
    seq: int = 1,
) -> Event:
    return Event(
        type=event_type,
        device_id=device_id,
        created_at=created_at,
        seq=seq,
        payload=payload,
    )


def _seed_mix(
    state: CatalogState,
    *,
    local_device_id: UUID,
    mix_id: UUID | None = None,
    artist_id: UUID | None = None,
) -> tuple[UUID, UUID]:
    artist_id = artist_id or new_id()
    mix_id = mix_id or new_id()
    t0 = datetime(2024, 1, 1, 12, 0, 0)
    apply(
        state,
        _event(
            EventType.ARTIST_ADDED,
            {
                "id": str(artist_id),
                "platform": Platform.SOUNDCLOUD.value,
                "platform_id": "artist-1",
                "name": "DJ Example",
                "url": "https://example.com/artist",
            },
            device_id=local_device_id,
            created_at=t0,
            seq=1,
        ),
        local_device_id=local_device_id,
        now=t0,
    )
    apply(
        state,
        _event(
            EventType.MIX_ADDED,
            {
                "id": str(mix_id),
                "artist_id": str(artist_id),
                "platform": Platform.SOUNDCLOUD.value,
                "platform_id": "mix-1",
                "title": "Shared",
                "url": "https://example.com/mix",
                "duration_seconds": 3600,
            },
            device_id=local_device_id,
            created_at=t0 + timedelta(seconds=1),
            seq=2,
        ),
        local_device_id=local_device_id,
        now=t0,
    )
    return artist_id, mix_id


def test_playhead_within_two_minutes_prefers_higher_position() -> None:
    local = uuid4()
    peer = uuid4()
    state = CatalogState()
    _, mix_id = _seed_mix(state, local_device_id=local)
    t0 = datetime(2024, 1, 1, 12, 0, 0)

    apply(
        state,
        _event(
            EventType.PLAYHEAD,
            {"mix_id": str(mix_id), "position_seconds": 100.0},
            device_id=local,
            created_at=t0,
            seq=3,
        ),
        local_device_id=local,
        now=t0,
    )
    apply(
        state,
        _event(
            EventType.PLAYHEAD,
            {"mix_id": str(mix_id), "position_seconds": 40.0},
            device_id=peer,
            created_at=t0 + timedelta(seconds=60),
            seq=1,
        ),
        local_device_id=local,
        now=t0,
    )

    assert state.playheads[mix_id].position_seconds == 100.0


def test_playhead_beyond_two_minutes_prefers_later_author_time() -> None:
    local = uuid4()
    peer = uuid4()
    state = CatalogState()
    _, mix_id = _seed_mix(state, local_device_id=local)
    t0 = datetime(2024, 1, 1, 12, 0, 0)

    apply(
        state,
        _event(
            EventType.PLAYHEAD,
            {"mix_id": str(mix_id), "position_seconds": 900.0},
            device_id=local,
            created_at=t0,
            seq=3,
        ),
        local_device_id=local,
        now=t0,
    )
    apply(
        state,
        _event(
            EventType.PLAYHEAD,
            {"mix_id": str(mix_id), "position_seconds": 50.0},
            device_id=peer,
            created_at=t0 + timedelta(seconds=180),
            seq=1,
        ),
        local_device_id=local,
        now=t0,
    )

    assert state.playheads[mix_id].position_seconds == 50.0


def test_playhead_same_device_accepts_rewind_within_near_window() -> None:
    """Same-Device Stop/seek-back wins; hybrid higher-position is cross-Device only."""
    local = uuid4()
    state = CatalogState()
    _, mix_id = _seed_mix(state, local_device_id=local)
    t0 = datetime(2024, 1, 1, 12, 0, 0)

    apply(
        state,
        _event(
            EventType.PLAYHEAD,
            {"mix_id": str(mix_id), "position_seconds": 100.0},
            device_id=local,
            created_at=t0,
            seq=3,
        ),
        local_device_id=local,
        now=t0,
    )
    apply(
        state,
        _event(
            EventType.PLAYHEAD,
            {"mix_id": str(mix_id), "position_seconds": 0.0},
            device_id=local,
            created_at=t0 + timedelta(seconds=30),
            seq=4,
        ),
        local_device_id=local,
        now=t0,
    )

    assert state.playheads[mix_id].position_seconds == 0.0
    assert state.playheads[mix_id].device_id == local


def test_artist_delete_is_sticky_against_later_mix_add() -> None:
    local = uuid4()
    peer = uuid4()
    state = CatalogState()
    artist_id, mix_id = _seed_mix(state, local_device_id=local)
    t0 = datetime(2024, 1, 1, 12, 0, 0)

    _, effects = apply(
        state,
        _event(
            EventType.ARTIST_DELETED,
            {"id": str(artist_id)},
            device_id=local,
            created_at=t0 + timedelta(seconds=2),
            seq=3,
        ),
        local_device_id=local,
        now=t0,
    )
    assert mix_id in effects.delete_files
    assert artist_id not in state.artists
    assert mix_id not in state.mixes

    apply(
        state,
        _event(
            EventType.MIX_ADDED,
            {
                "id": str(mix_id),
                "artist_id": str(artist_id),
                "platform": Platform.SOUNDCLOUD.value,
                "platform_id": "mix-1",
                "title": "Shared",
                "url": "https://example.com/mix",
                "duration_seconds": 3600,
            },
            device_id=peer,
            created_at=t0 + timedelta(seconds=3),
            seq=1,
        ),
        local_device_id=local,
        now=t0,
    )
    apply(
        state,
        _event(
            EventType.ARTIST_ADDED,
            {
                "id": str(artist_id),
                "platform": Platform.SOUNDCLOUD.value,
                "platform_id": "artist-1",
                "name": "DJ Example",
                "url": "https://example.com/artist",
            },
            device_id=peer,
            created_at=t0 + timedelta(seconds=3),
            seq=2,
        ),
        local_device_id=local,
        now=t0,
    )

    assert artist_id not in state.artists
    assert mix_id not in state.mixes


def test_tags_and_stars_last_writer_wins_by_author_time() -> None:
    local = uuid4()
    peer = uuid4()
    state = CatalogState()
    _, mix_id = _seed_mix(state, local_device_id=local)
    t0 = datetime(2024, 1, 1, 12, 0, 0)

    apply(
        state,
        _event(
            EventType.MIX_RATED,
            {"mix_id": str(mix_id), "stars": int(Stars.FIVE)},
            device_id=local,
            created_at=t0 + timedelta(seconds=1),
            seq=3,
        ),
        local_device_id=local,
        now=t0,
    )
    apply(
        state,
        _event(
            EventType.MIX_TAG_ADDED,
            {"mix_id": str(mix_id), "tag": "laptop"},
            device_id=local,
            created_at=t0 + timedelta(seconds=1),
            seq=4,
        ),
        local_device_id=local,
        now=t0,
    )
    apply(
        state,
        _event(
            EventType.MIX_RATED,
            {"mix_id": str(mix_id), "stars": int(Stars.TWO)},
            device_id=peer,
            created_at=t0 + timedelta(seconds=2),
            seq=1,
        ),
        local_device_id=local,
        now=t0,
    )
    apply(
        state,
        _event(
            EventType.MIX_TAG_ADDED,
            {"mix_id": str(mix_id), "tag": "phone"},
            device_id=peer,
            created_at=t0 + timedelta(seconds=2),
            seq=2,
        ),
        local_device_id=local,
        now=t0,
    )

    mix = state.mixes[mix_id]
    assert mix.stars == Stars.TWO
    assert mix.tags == ["laptop", "phone"]


def test_mix_tag_remove_beats_older_add() -> None:
    local = uuid4()
    state = CatalogState()
    _, mix_id = _seed_mix(state, local_device_id=local)
    t0 = datetime(2024, 1, 1, 12, 0, 0)

    apply(
        state,
        _event(
            EventType.MIX_TAG_ADDED,
            {"mix_id": str(mix_id), "tag": "laptop"},
            device_id=local,
            created_at=t0 + timedelta(seconds=1),
            seq=3,
        ),
        local_device_id=local,
        now=t0,
    )
    apply(
        state,
        _event(
            EventType.MIX_TAG_REMOVED,
            {"mix_id": str(mix_id), "tag": "laptop"},
            device_id=local,
            created_at=t0 + timedelta(seconds=2),
            seq=4,
        ),
        local_device_id=local,
        now=t0,
    )

    assert state.mixes[mix_id].tags == []


def test_concurrent_mix_tag_adds_survive_under_replay() -> None:
    local = uuid4()
    peer = uuid4()
    artist_id = new_id()
    mix_id = new_id()
    t0 = datetime(2024, 1, 1, 12, 0, 0)
    events = [
        _event(
            EventType.ARTIST_ADDED,
            {
                "id": str(artist_id),
                "platform": Platform.SOUNDCLOUD.value,
                "platform_id": "artist-1",
                "name": "DJ Example",
                "url": "https://example.com/artist",
            },
            device_id=local,
            created_at=t0,
            seq=1,
        ),
        _event(
            EventType.MIX_ADDED,
            {
                "id": str(mix_id),
                "artist_id": str(artist_id),
                "platform": Platform.SOUNDCLOUD.value,
                "platform_id": "mix-1",
                "title": "Shared",
                "url": "https://example.com/mix",
                "duration_seconds": 3600,
            },
            device_id=local,
            created_at=t0 + timedelta(seconds=1),
            seq=2,
        ),
        _event(
            EventType.MIX_TAG_ADDED,
            {"mix_id": str(mix_id), "tag": "laptop"},
            device_id=local,
            created_at=t0 + timedelta(seconds=2),
            seq=3,
        ),
        _event(
            EventType.MIX_TAG_ADDED,
            {"mix_id": str(mix_id), "tag": "phone"},
            device_id=peer,
            created_at=t0 + timedelta(seconds=2),
            seq=1,
        ),
    ]

    forward = CatalogState()
    reverse = CatalogState()
    replay(forward, events, local_device_id=local, now=t0)
    replay(reverse, list(reversed(events)), local_device_id=local, now=t0)

    assert sorted(forward.mixes[mix_id].tags) == sorted(reverse.mixes[mix_id].tags) == [
        "laptop",
        "phone",
    ]


def test_played_is_sticky_and_reject_beats_older_unreject() -> None:
    local = uuid4()
    peer = uuid4()
    state = CatalogState()
    _, mix_id = _seed_mix(state, local_device_id=local)
    t0 = datetime(2024, 1, 1, 12, 0, 0)

    apply(
        state,
        _event(
            EventType.PLAYED,
            {"mix_id": str(mix_id)},
            device_id=peer,
            created_at=t0 + timedelta(seconds=1),
            seq=1,
        ),
        local_device_id=local,
        now=t0,
    )
    _, reject_effects = apply(
        state,
        _event(
            EventType.MIX_REJECTED,
            {"mix_id": str(mix_id)},
            device_id=local,
            created_at=t0 + timedelta(seconds=2),
            seq=3,
        ),
        local_device_id=local,
        now=t0,
    )
    apply(
        state,
        _event(
            EventType.MIX_UNREJECTED,
            {"mix_id": str(mix_id)},
            device_id=peer,
            created_at=t0 + timedelta(seconds=1),
            seq=2,
        ),
        local_device_id=local,
        now=t0,
    )

    mix = state.mixes[mix_id]
    assert mix.played is True
    assert mix.rejected is True
    assert mix.rejected_at == t0 + timedelta(seconds=2)
    # File delete is deferred Soft → Hard (agent-local), not a projection effect.
    assert reject_effects.delete_files == []


def test_replay_order_does_not_change_converged_catalog() -> None:
    local = uuid4()
    peer = uuid4()
    artist_id = new_id()
    mix_id = new_id()
    t0 = datetime(2024, 1, 1, 12, 0, 0)
    events = [
        _event(
            EventType.ARTIST_ADDED,
            {
                "id": str(artist_id),
                "platform": Platform.SOUNDCLOUD.value,
                "platform_id": "artist-1",
                "name": "DJ Example",
                "url": "https://example.com/artist",
            },
            device_id=local,
            created_at=t0,
            seq=1,
        ),
        _event(
            EventType.MIX_ADDED,
            {
                "id": str(mix_id),
                "artist_id": str(artist_id),
                "platform": Platform.SOUNDCLOUD.value,
                "platform_id": "mix-1",
                "title": "Shared",
                "url": "https://example.com/mix",
                "duration_seconds": 3600,
            },
            device_id=local,
            created_at=t0 + timedelta(seconds=1),
            seq=2,
        ),
        _event(
            EventType.MIX_RATED,
            {"mix_id": str(mix_id), "stars": int(Stars.FIVE)},
            device_id=local,
            created_at=t0 + timedelta(seconds=2),
            seq=3,
        ),
        _event(
            EventType.MIX_TAGGED,
            {"mix_id": str(mix_id), "tags": ["a"]},
            device_id=local,
            created_at=t0 + timedelta(seconds=2),
            seq=4,
        ),
        _event(
            EventType.MIX_RATED,
            {"mix_id": str(mix_id), "stars": int(Stars.TWO)},
            device_id=peer,
            created_at=t0 + timedelta(seconds=3),
            seq=1,
        ),
        _event(
            EventType.MIX_TAGGED,
            {"mix_id": str(mix_id), "tags": ["b"]},
            device_id=peer,
            created_at=t0 + timedelta(seconds=3),
            seq=2,
        ),
        _event(
            EventType.PLAYED,
            {"mix_id": str(mix_id)},
            device_id=peer,
            created_at=t0 + timedelta(seconds=3),
            seq=3,
        ),
    ]

    forward = CatalogState()
    reverse = CatalogState()
    replay(forward, events, local_device_id=local, now=t0)
    replay(reverse, list(reversed(events)), local_device_id=local, now=t0)

    assert forward.mixes[mix_id].stars == reverse.mixes[mix_id].stars == Stars.TWO
    assert forward.mixes[mix_id].tags == reverse.mixes[mix_id].tags == ["b"]
    assert forward.mixes[mix_id].played is True
    assert reverse.mixes[mix_id].played is True


def _intent_payload(
    intent_id: UUID,
    *,
    name: str = "Plan",
    artist_ids: list[UUID] | None = None,
    seed: int = 1,
) -> dict:
    return {
        "id": str(intent_id),
        "name": name,
        "tags": [],
        "artist_ids": [str(aid) for aid in (artist_ids or [])],
        "platforms": [Platform.SOUNDCLOUD.value],
        "distribution": {
            "five": 0.3,
            "four": 0.2,
            "three": 0.1,
            "two": 0.05,
            "one": 0.05,
            "unrated": 0.3,
        },
        "device_hours": [],
        "seed": seed,
    }


def test_intent_delete_removes_folder_effect() -> None:
    local = uuid4()
    state = CatalogState()
    intent_id = new_id()
    t0 = datetime(2024, 1, 1, 12, 0, 0)
    apply(
        state,
        _event(
            EventType.INTENT_UPSERTED,
            _intent_payload(intent_id),
            device_id=local,
            created_at=t0,
            seq=1,
        ),
        local_device_id=local,
        now=t0,
    )
    _, effects = apply(
        state,
        _event(
            EventType.INTENT_DELETED,
            {"id": str(intent_id)},
            device_id=local,
            created_at=t0 + timedelta(seconds=1),
            seq=2,
        ),
        local_device_id=local,
        now=t0,
    )
    assert intent_id not in state.intents
    assert effects.remove_intent_folders == [intent_id]


def test_artist_delete_removes_artistless_intent() -> None:
    local = uuid4()
    state = CatalogState()
    artist_id, _ = _seed_mix(state, local_device_id=local)
    intent_id = new_id()
    t0 = datetime(2024, 1, 1, 12, 0, 0)
    apply(
        state,
        _event(
            EventType.INTENT_UPSERTED,
            _intent_payload(intent_id, artist_ids=[artist_id]),
            device_id=local,
            created_at=t0 + timedelta(seconds=2),
            seq=3,
        ),
        local_device_id=local,
        now=t0,
    )
    assert intent_id in state.intents

    _, effects = apply(
        state,
        _event(
            EventType.ARTIST_DELETED,
            {"id": str(artist_id)},
            device_id=local,
            created_at=t0 + timedelta(seconds=3),
            seq=4,
        ),
        local_device_id=local,
        now=t0,
    )
    assert intent_id not in state.intents
    assert effects.remove_intent_folders == [intent_id]

    # Older upsert cannot resurrect the artistless intent.
    apply(
        state,
        _event(
            EventType.INTENT_UPSERTED,
            _intent_payload(intent_id, artist_ids=[artist_id], seed=2),
            device_id=local,
            created_at=t0 + timedelta(seconds=2),
            seq=3,
        ),
        local_device_id=local,
        now=t0,
    )
    assert intent_id not in state.intents


def test_artist_delete_strips_artist_from_multi_artist_intent() -> None:
    local = uuid4()
    state = CatalogState()
    artist_a, _ = _seed_mix(state, local_device_id=local)
    artist_b = new_id()
    t0 = datetime(2024, 1, 1, 12, 0, 0)
    apply(
        state,
        _event(
            EventType.ARTIST_ADDED,
            {
                "id": str(artist_b),
                "platform": Platform.SOUNDCLOUD.value,
                "platform_id": "artist-2",
                "name": "Other",
                "url": "https://example.com/other",
            },
            device_id=local,
            created_at=t0 + timedelta(seconds=2),
            seq=3,
        ),
        local_device_id=local,
        now=t0,
    )
    intent_id = new_id()
    apply(
        state,
        _event(
            EventType.INTENT_UPSERTED,
            _intent_payload(intent_id, artist_ids=[artist_a, artist_b]),
            device_id=local,
            created_at=t0 + timedelta(seconds=3),
            seq=4,
        ),
        local_device_id=local,
        now=t0,
    )

    _, effects = apply(
        state,
        _event(
            EventType.ARTIST_DELETED,
            {"id": str(artist_a)},
            device_id=local,
            created_at=t0 + timedelta(seconds=4),
            seq=5,
        ),
        local_device_id=local,
        now=t0,
    )
    assert intent_id in state.intents
    assert state.intents[intent_id].artist_ids == [artist_b]
    assert effects.remove_intent_folders == []


def test_replay_artist_delete_repairs_orphan_artist_filter() -> None:
    """Existing ARTIST_DELETED in the log strips/removes intents on replay."""
    local = uuid4()
    artist_id = new_id()
    mix_id = new_id()
    intent_id = new_id()
    t0 = datetime(2024, 1, 1, 12, 0, 0)
    events = [
        _event(
            EventType.ARTIST_ADDED,
            {
                "id": str(artist_id),
                "platform": Platform.SOUNDCLOUD.value,
                "platform_id": "artist-1",
                "name": "DJ Example",
                "url": "https://example.com/artist",
            },
            device_id=local,
            created_at=t0,
            seq=1,
        ),
        _event(
            EventType.MIX_ADDED,
            {
                "id": str(mix_id),
                "artist_id": str(artist_id),
                "platform": Platform.SOUNDCLOUD.value,
                "platform_id": "mix-1",
                "title": "Shared",
                "url": "https://example.com/mix",
                "duration_seconds": 3600,
            },
            device_id=local,
            created_at=t0 + timedelta(seconds=1),
            seq=2,
        ),
        _event(
            EventType.INTENT_UPSERTED,
            _intent_payload(intent_id, artist_ids=[artist_id]),
            device_id=local,
            created_at=t0 + timedelta(seconds=2),
            seq=3,
        ),
        _event(
            EventType.ARTIST_DELETED,
            {"id": str(artist_id)},
            device_id=local,
            created_at=t0 + timedelta(seconds=3),
            seq=4,
        ),
    ]
    state = CatalogState()
    _, effects = replay(state, events, local_device_id=local, now=t0)
    assert artist_id not in state.artists
    assert intent_id not in state.intents
    assert intent_id in effects.remove_intent_folders


def test_intent_upsert_drops_deleted_artist_ids() -> None:
    local = uuid4()
    state = CatalogState()
    artist_id, _ = _seed_mix(state, local_device_id=local)
    t0 = datetime(2024, 1, 1, 12, 0, 0)
    apply(
        state,
        _event(
            EventType.ARTIST_DELETED,
            {"id": str(artist_id)},
            device_id=local,
            created_at=t0 + timedelta(seconds=2),
            seq=3,
        ),
        local_device_id=local,
        now=t0,
    )
    intent_id = new_id()
    apply(
        state,
        _event(
            EventType.INTENT_UPSERTED,
            _intent_payload(intent_id, artist_ids=[artist_id]),
            device_id=local,
            created_at=t0 + timedelta(seconds=3),
            seq=4,
        ),
        local_device_id=local,
        now=t0,
    )
    assert intent_id in state.intents
    assert state.intents[intent_id].artist_ids == []


def test_artist_delete_strips_sequence_and_assignment_orphans() -> None:
    """ARTIST_DELETED removes mix_ids from Sequence/Assignment without waiting for rebuild."""
    local = uuid4()
    device_id = uuid4()
    state = CatalogState()
    artist_gone, mix_gone = _seed_mix(state, local_device_id=local)
    artist_keep = new_id()
    mix_keep = new_id()
    t0 = datetime(2024, 1, 1, 12, 0, 0)
    apply(
        state,
        _event(
            EventType.ARTIST_ADDED,
            {
                "id": str(artist_keep),
                "platform": Platform.SOUNDCLOUD.value,
                "platform_id": "artist-keep",
                "name": "Keep",
                "url": "https://example.com/keep",
            },
            device_id=local,
            created_at=t0 + timedelta(seconds=2),
            seq=3,
        ),
        local_device_id=local,
        now=t0,
    )
    apply(
        state,
        _event(
            EventType.MIX_ADDED,
            {
                "id": str(mix_keep),
                "artist_id": str(artist_keep),
                "platform": Platform.SOUNDCLOUD.value,
                "platform_id": "mix-keep",
                "title": "Keep Mix",
                "url": "https://example.com/keep-mix",
                "duration_seconds": 1800,
            },
            device_id=local,
            created_at=t0 + timedelta(seconds=3),
            seq=4,
        ),
        local_device_id=local,
        now=t0,
    )
    intent_id = new_id()
    apply(
        state,
        _event(
            EventType.INTENT_UPSERTED,
            {
                **_intent_payload(intent_id),
                "device_hours": [
                    {
                        "device_id": str(device_id),
                        "budget_seconds": 7200,
                        "expires_at": None,
                    }
                ],
            },
            device_id=local,
            created_at=t0 + timedelta(seconds=4),
            seq=5,
        ),
        local_device_id=local,
        now=t0,
    )
    apply(
        state,
        _event(
            EventType.SEQUENCE_BUILT,
            {
                "intent_id": str(intent_id),
                "entries": [
                    {
                        "mix_id": str(mix_gone),
                        "position": 0,
                        "bucket": StarBucket.UNRATED.value,
                    },
                    {
                        "mix_id": str(mix_keep),
                        "position": 1,
                        "bucket": StarBucket.UNRATED.value,
                    },
                ],
            },
            device_id=local,
            created_at=t0 + timedelta(seconds=5),
            seq=6,
        ),
        local_device_id=local,
        now=t0,
    )
    apply(
        state,
        _event(
            EventType.ASSIGNMENT_SET,
            {
                "intent_id": str(intent_id),
                "device_id": str(device_id),
                "mix_ids": [str(mix_gone), str(mix_keep)],
                "budget_seconds": 7200,
            },
            device_id=local,
            created_at=t0 + timedelta(seconds=6),
            seq=7,
        ),
        local_device_id=local,
        now=t0,
    )

    apply(
        state,
        _event(
            EventType.ARTIST_DELETED,
            {"id": str(artist_gone)},
            device_id=local,
            created_at=t0 + timedelta(seconds=7),
            seq=8,
        ),
        local_device_id=local,
        now=t0,
    )

    assert mix_gone not in state.mixes
    assert mix_keep in state.mixes
    sequence = state.sequences[intent_id]
    assert [e.mix_id for e in sequence.entries] == [mix_keep]
    assert sequence.entries[0].position == 0
    assignment = state.assignments[(intent_id, device_id)]
    assert assignment.mix_ids == [mix_keep]


def test_sequence_built_drops_unknown_mix_ids() -> None:
    """Late SEQUENCE_BUILT listing deleted Releases keeps only Catalog mixes."""
    local = uuid4()
    state = CatalogState()
    artist_id, mix_id = _seed_mix(state, local_device_id=local)
    orphan_id = new_id()
    intent_id = new_id()
    t0 = datetime(2024, 1, 1, 12, 0, 0)
    apply(
        state,
        _event(
            EventType.INTENT_UPSERTED,
            _intent_payload(intent_id),
            device_id=local,
            created_at=t0 + timedelta(seconds=2),
            seq=3,
        ),
        local_device_id=local,
        now=t0,
    )
    apply(
        state,
        _event(
            EventType.ARTIST_DELETED,
            {"id": str(artist_id)},
            device_id=local,
            created_at=t0 + timedelta(seconds=3),
            seq=4,
        ),
        local_device_id=local,
        now=t0,
    )
    assert mix_id not in state.mixes

    apply(
        state,
        _event(
            EventType.SEQUENCE_BUILT,
            {
                "intent_id": str(intent_id),
                "entries": [
                    {
                        "mix_id": str(mix_id),
                        "position": 0,
                        "bucket": StarBucket.UNRATED.value,
                    },
                    {
                        "mix_id": str(orphan_id),
                        "position": 1,
                        "bucket": StarBucket.FIVE.value,
                    },
                ],
            },
            device_id=local,
            created_at=t0 + timedelta(seconds=4),
            seq=5,
        ),
        local_device_id=local,
        now=t0,
    )

    assert state.sequences[intent_id].entries == []


def test_cache_presence_lww_and_unpair_clears_holders() -> None:
    local = new_id()
    peer = new_id()
    state = CatalogState()
    state.local_device_id = local
    t0 = datetime(2024, 1, 1, 12, 0, 0)
    _, mix_id = _seed_mix(state, local_device_id=local)

    apply(
        state,
        _event(
            EventType.DEVICE_PAIRED,
            {
                "id": str(peer),
                "name": "peer",
                "public_key_pem": "pem",
                "priority": 50,
            },
            device_id=local,
            created_at=t0 + timedelta(seconds=2),
            seq=3,
        ),
        local_device_id=local,
        now=t0,
    )
    apply(
        state,
        _event(
            EventType.RELEASE_CACHED,
            {"mix_id": str(mix_id)},
            device_id=peer,
            created_at=t0 + timedelta(seconds=3),
            seq=1,
        ),
        local_device_id=local,
        now=t0,
    )
    assert state.cache_holders[(mix_id, peer)] is True

    # Older uncached loses to newer cached.
    apply(
        state,
        _event(
            EventType.RELEASE_UNCACHED,
            {"mix_id": str(mix_id)},
            device_id=peer,
            created_at=t0 + timedelta(seconds=2),
            seq=1,
        ),
        local_device_id=local,
        now=t0,
    )
    assert state.cache_holders[(mix_id, peer)] is True

    apply(
        state,
        _event(
            EventType.RELEASE_UNCACHED,
            {"mix_id": str(mix_id)},
            device_id=peer,
            created_at=t0 + timedelta(seconds=4),
            seq=2,
        ),
        local_device_id=local,
        now=t0,
    )
    assert state.cache_holders[(mix_id, peer)] is False

    apply(
        state,
        _event(
            EventType.DEVICE_UNPAIRED,
            {"id": str(peer)},
            device_id=local,
            created_at=t0 + timedelta(seconds=5),
            seq=4,
        ),
        local_device_id=local,
        now=t0,
    )
    assert (mix_id, peer) not in state.cache_holders


def test_device_renamed_self_only_updates_name() -> None:
    local = new_id()
    peer = new_id()
    other = new_id()
    state = CatalogState()
    state.local_device_id = local
    t0 = datetime(2024, 1, 1, 12, 0, 0)
    pem = "pem-peer"
    apply(
        state,
        _event(
            EventType.DEVICE_PAIRED,
            {
                "id": str(peer),
                "name": "OldPeer",
                "public_key_pem": pem,
                "priority": 50,
            },
            device_id=local,
            created_at=t0,
            seq=1,
        ),
        local_device_id=local,
        now=t0,
    )
    assert state.devices[peer].name == "OldPeer"
    assert state.devices[peer].public_key_pem == pem

    apply(
        state,
        _event(
            EventType.DEVICE_RENAMED,
            {"id": str(peer), "name": "Kitchen"},
            device_id=peer,
            created_at=t0 + timedelta(seconds=1),
            seq=1,
        ),
        local_device_id=local,
        now=t0,
    )
    assert state.devices[peer].name == "Kitchen"
    assert state.devices[peer].public_key_pem == pem

    # Forged rename (author ≠ payload id) is a no-op.
    apply(
        state,
        _event(
            EventType.DEVICE_RENAMED,
            {"id": str(peer), "name": "Hacked"},
            device_id=other,
            created_at=t0 + timedelta(seconds=2),
            seq=1,
        ),
        local_device_id=local,
        now=t0,
    )
    assert state.devices[peer].name == "Kitchen"

    # Unknown device id does not create trust.
    stranger = new_id()
    apply(
        state,
        _event(
            EventType.DEVICE_RENAMED,
            {"id": str(stranger), "name": "Ghost"},
            device_id=stranger,
            created_at=t0 + timedelta(seconds=3),
            seq=1,
        ),
        local_device_id=local,
        now=t0,
    )
    assert stranger not in state.devices


def _apply_listening(
    state: CatalogState,
    local: UUID,
    event_type: EventType,
    payload: dict,
    *,
    device_id: UUID,
    at: datetime,
    seq: int = 1,
) -> None:
    apply(
        state,
        _event(event_type, payload, device_id=device_id, created_at=at, seq=seq),
        local_device_id=local,
        now=at,
    )


def test_mesh_listening_defaults_to_stopped_without_focus_or_current() -> None:
    state = CatalogState()
    assert state.focused_intent_id is None
    assert state.current_release_id is None
    assert state.listening_mode == "stopped"


def test_mesh_listening_events_project_and_null_clears_current() -> None:
    local = new_id()
    state = CatalogState()
    t0 = datetime(2024, 1, 1, 12, 0, 0)
    intent_id, mix_id = new_id(), new_id()
    _apply_listening(
        state, local, EventType.FOCUSED_INTENT_SET,
        {"intent_id": str(intent_id)}, device_id=local, at=t0, seq=1,
    )
    _apply_listening(
        state, local, EventType.CURRENT_RELEASE_SET,
        {"mix_id": str(mix_id)}, device_id=local, at=t0 + timedelta(seconds=1), seq=2,
    )
    _apply_listening(
        state, local, EventType.LISTENING_MODE_SET,
        {"mode": "playing"}, device_id=local, at=t0 + timedelta(seconds=2), seq=3,
    )
    assert state.focused_intent_id == intent_id
    assert state.current_release_id == mix_id
    assert state.listening_mode == "playing"

    _apply_listening(
        state, local, EventType.CURRENT_RELEASE_SET,
        {"mix_id": None}, device_id=local, at=t0 + timedelta(seconds=3), seq=4,
    )
    assert state.current_release_id is None
    assert state.focused_intent_id == intent_id
    assert state.listening_mode == "playing"


def test_mesh_listening_lww_is_mesh_wide_and_order_independent() -> None:
    local, peer = new_id(), new_id()
    t0 = datetime(2024, 1, 1, 12, 0, 0)
    old_intent, new_intent = new_id(), new_id()
    events = [
        _event(
            EventType.FOCUSED_INTENT_SET, {"intent_id": str(new_intent)},
            device_id=peer, created_at=t0 + timedelta(seconds=5), seq=1,
        ),
        _event(
            EventType.FOCUSED_INTENT_SET, {"intent_id": str(old_intent)},
            device_id=local, created_at=t0 + timedelta(seconds=1), seq=1,
        ),
        _event(
            EventType.LISTENING_MODE_SET, {"mode": "paused"},
            device_id=peer, created_at=t0 + timedelta(seconds=5), seq=2,
        ),
        _event(
            EventType.LISTENING_MODE_SET, {"mode": "playing"},
            device_id=local, created_at=t0 + timedelta(seconds=2), seq=2,
        ),
    ]
    for ordered in (events, list(reversed(events))):
        state = CatalogState()
        for event in ordered:
            apply(state, event, local_device_id=local, now=t0)
        assert state.focused_intent_id == new_intent
        assert state.listening_mode == "paused"


def test_mesh_listening_rejects_invalid_payloads() -> None:
    import pytest

    local = new_id()
    state = CatalogState()
    t0 = datetime(2024, 1, 1, 12, 0, 0)
    bad: list[tuple[EventType, dict]] = [
        (EventType.LISTENING_MODE_SET, {"mode": "dancing"}),
        (EventType.LISTENING_MODE_SET, {}),
        (EventType.FOCUSED_INTENT_SET, {"intent_id": None}),
        (EventType.FOCUSED_INTENT_SET, {"intent_id": "nope"}),
        (EventType.CURRENT_RELEASE_SET, {}),
        (EventType.CURRENT_RELEASE_SET, {"mix_id": "nope"}),
    ]
    for event_type, payload in bad:
        with pytest.raises((ValueError, KeyError)):
            _apply_listening(state, local, event_type, payload, device_id=local, at=t0)
    assert state.focused_intent_id is None
    assert state.current_release_id is None
    assert state.listening_mode == "stopped"


def test_mesh_listening_survives_snapshot_roundtrip_and_clear() -> None:
    from tunebag.projection import dump_catalog_snapshot, load_catalog_snapshot

    local = new_id()
    state = CatalogState()
    t0 = datetime(2024, 1, 1, 12, 0, 0)
    intent_id, mix_id = new_id(), new_id()
    for seq, (event_type, payload) in enumerate(
        [
            (EventType.FOCUSED_INTENT_SET, {"intent_id": str(intent_id)}),
            (EventType.CURRENT_RELEASE_SET, {"mix_id": str(mix_id)}),
            (EventType.LISTENING_MODE_SET, {"mode": "paused"}),
        ],
        start=1,
    ):
        _apply_listening(
            state, local, event_type, payload,
            device_id=local, at=t0 + timedelta(seconds=seq), seq=seq,
        )
    blob = dump_catalog_snapshot(state)
    loaded = CatalogState()
    load_catalog_snapshot(loaded, blob)
    assert loaded.focused_intent_id == intent_id
    assert loaded.current_release_id == mix_id
    assert loaded.listening_mode == "paused"

    loaded.clear_projection()
    assert loaded.focused_intent_id is None
    assert loaded.current_release_id is None
    assert loaded.listening_mode == "stopped"


def test_past_cleared_beats_older_played_and_skipped_and_is_order_independent() -> None:
    local, peer = new_id(), new_id()
    t0 = datetime(2024, 1, 1, 12, 0, 0)

    def build() -> tuple[CatalogState, UUID, list[Event]]:
        state = CatalogState()
        _, mix_id = _seed_mix(state, local_device_id=local)
        payload = {"mix_id": str(mix_id)}
        events = [
            _event(EventType.PLAYED, payload, device_id=local, created_at=t0 + timedelta(seconds=1), seq=10),
            _event(EventType.SKIPPED, payload, device_id=local, created_at=t0 + timedelta(seconds=2), seq=11),
            _event(EventType.PAST_CLEARED, payload, device_id=peer, created_at=t0 + timedelta(seconds=3), seq=1),
        ]
        return state, mix_id, events

    for reverse in (False, True):
        state, mix_id, events = build()
        for event in reversed(events) if reverse else events:
            apply(state, event, local_device_id=local, now=t0)
        mix = state.mixes[mix_id]
        assert mix.played is False and mix.skipped is False
        assert mix_id not in state.played_mix_ids and mix_id not in state.skipped_mix_ids


def test_played_after_past_cleared_sticks_again_and_mix_added_cannot_revive_a_clear() -> None:
    local = new_id()
    t0 = datetime(2024, 1, 1, 12, 0, 0)
    state = CatalogState()
    artist_id, mix_id = _seed_mix(state, local_device_id=local)
    payload = {"mix_id": str(mix_id)}
    for kind, secs, seq in (
        (EventType.PLAYED, 1, 10),
        (EventType.PAST_CLEARED, 2, 11),
    ):
        apply(
            state,
            _event(kind, payload, device_id=local, created_at=t0 + timedelta(seconds=secs), seq=seq),
            local_device_id=local,
            now=t0,
        )
    assert state.mixes[mix_id].played is False
    # A re-delivered Mix add must not resurrect the cleared flag from the old Mix row.
    apply(
        state,
        _event(
            EventType.MIX_ADDED,
            {
                "id": str(mix_id),
                "artist_id": str(artist_id),
                "platform": Platform.SOUNDCLOUD.value,
                "platform_id": "mix-1",
                "title": "Shared",
                "url": "https://example.com/mix",
                "duration_seconds": 3600,
            },
            device_id=local,
            created_at=t0 + timedelta(seconds=3),
            seq=12,
        ),
        local_device_id=local,
        now=t0,
    )
    assert state.mixes[mix_id].played is False

    apply(
        state,
        _event(EventType.PLAYED, payload, device_id=local, created_at=t0 + timedelta(seconds=4), seq=13),
        local_device_id=local,
        now=t0,
    )
    assert state.mixes[mix_id].played is True
