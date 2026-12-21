"""Catalog projection: pure Event → CatalogState + local File/folder effects.

DeviceAgent owns Event-log I/O and executes ``LocalEffects``. Merge rules match
CONTEXT.md (sticky Played/Skipped/Artist delete, LWW fields, hybrid Playhead).
"""

from __future__ import annotations

import json
from dataclasses import dataclass, field
from datetime import UTC, datetime
from pathlib import Path
from typing import Any
from uuid import UUID

from tunebag.domain import (
    Artist,
    Assignment,
    Device,
    DeviceHours,
    Intent,
    Mix,
    Platform,
    Playhead,
    Sequence,
    SequenceEntry,
    StarBucket,
    Stars,
)
from tunebag.event_payloads import decode_intent, decode_mix_added
from tunebag.events import Event, EventType

PLAYHEAD_NEAR_SECONDS = 120.0
# Bump when apply/merge shape or snapshot codec fields change.
PROJECTION_VERSION = 5

_LISTENING_MODES = frozenset({"playing", "paused", "stopped"})

MergeKey = tuple[str, ...]
# Author time first (causal on one Device); (device_id, seq, id) breaks ties.
MergeWin = tuple[datetime, UUID, int, UUID]


@dataclass
class LocalEffects:
    """Device-local reactions that are not part of the Catalog projection."""

    delete_files: list[UUID] = field(default_factory=list)
    remove_intent_folders: list[UUID] = field(default_factory=list)


class CatalogState:
    """Projected Catalog plus merge bookkeeping (replayable from the Event log)."""

    def __init__(self, data_dir: Path | None = None) -> None:
        self.data_dir = data_dir or Path.home() / ".tunebag"
        self.artists: dict[UUID, Artist] = {}
        self.mixes: dict[UUID, Mix] = {}
        self.intents: dict[UUID, Intent] = {}
        self.sequences: dict[UUID, Sequence] = {}
        self.assignments: dict[tuple[UUID, UUID], Assignment] = {}
        self.devices: dict[UUID, Device] = {}
        self.playheads: dict[UUID, Playhead] = {}
        self.local_device_id: UUID | None = None
        # Deterministic merge bookkeeping (same events ⇒ same Catalog).
        self.merge_wins: dict[MergeKey, MergeWin] = {}
        self.deleted_artists: set[UUID] = set()
        self.rejected_mix_ids: set[UUID] = set()
        # Winning Reject Event author time (for Soft window / API snapshots).
        self.rejected_at_by_mix: dict[UUID, datetime] = {}
        self.played_mix_ids: set[UUID] = set()
        self.skipped_mix_ids: set[UUID] = set()
        # Author time of the winning `skipped` Event per Release (Playlog past ordering).
        self.skipped_at_by_mix: dict[UUID, datetime] = {}
        # Source Intent a Release was retired from (`intent_id` on played / skipped, LWW):
        # where Previous-restore returns it (ADR-0017).
        self.past_source_intents: dict[UUID, UUID] = {}
        self.pending_tag_presence: dict[UUID, dict[str, bool]] = {}
        self.pending_stars: dict[UUID, Stars] = {}
        self.pending_last_heard: dict[UUID, datetime] = {}
        self.pending_sequences: dict[UUID, Sequence] = {}
        self.pending_assignments: dict[tuple[UUID, UUID], Assignment | None] = {}
        # Sticky until local re-pair; remote DEVICE_PAIRED cannot undo.
        self.unpaired_device_ids: set[UUID] = set()
        # LWW Cache presence per (mix_id, holder device_id).
        self.cache_holders: dict[tuple[UUID, UUID], bool] = {}
        # Content-hash keyed proven Netscape cookie blobs (origin_cookies_set).
        self.origin_cookie_pool: dict[str, dict[str, Any]] = {}
        # Mesh-wide Focus / Current / Listening mode (ADR-0017), LWW via merge_wins.
        self.focused_intent_id: UUID | None = None
        self.current_release_id: UUID | None = None
        self.listening_mode: str = "stopped"
        # Tag → Mix count across the Catalog (suggestions / picker seed).
        self.available_tags: dict[str, int] = {}

    def add_artist(self, artist: Artist) -> Artist:
        self.artists[artist.id] = artist
        return artist

    def delete_artist(self, artist_id: UUID) -> list[UUID]:
        """Remove artist and their mixes; return removed mix ids."""
        self.artists.pop(artist_id, None)
        removed: list[UUID] = []
        for mix_id, mix in list(self.mixes.items()):
            if mix.artist_id != artist_id:
                continue
            _forget_mix_tags_in_available(self, mix.tags)
            del self.mixes[mix_id]
            self.playheads.pop(mix_id, None)
            removed.append(mix_id)
        return removed

    def add_mix(self, mix: Mix) -> Mix:
        self.mixes[mix.id] = mix
        return mix

    def upsert_intent(self, intent: Intent) -> Intent:
        self.intents[intent.id] = intent
        return intent

    def delete_intent(self, intent_id: UUID) -> None:
        self.intents.pop(intent_id, None)
        self.sequences.pop(intent_id, None)
        for key in [key for key in self.assignments if key[0] == intent_id]:
            del self.assignments[key]

    def set_sequence(self, sequence: Sequence) -> Sequence:
        self.sequences[sequence.intent_id] = sequence
        return sequence

    def set_assignment(self, assignment: Assignment) -> Assignment:
        self.assignments[(assignment.intent_id, assignment.device_id)] = assignment
        return assignment

    def clear_assignment(self, intent_id: UUID, device_id: UUID) -> None:
        self.assignments.pop((intent_id, device_id), None)

    def add_device(self, device: Device) -> Device:
        self.devices[device.id] = device
        return device

    def remove_device(self, device_id: UUID) -> None:
        self.devices.pop(device_id, None)

    def set_playhead(self, playhead: Playhead) -> Playhead:
        """Store Playhead as given; hybrid merge is decided by ``apply``."""
        self.playheads[playhead.mix_id] = playhead
        return playhead

    def tag_counts(self) -> dict[str, int]:
        return dict(self.available_tags)

    def all_tags(self) -> list[str]:
        return sorted(self.tag_counts())

    def suggest_tags(self, prefix: str, limit: int = 6) -> list[str]:
        needle = prefix.strip().lower()
        counts = self.available_tags
        matches = [name for name in counts if name.startswith(needle)]
        matches.sort(key=lambda name: (-counts[name], name))
        return matches[:limit]

    def available_tag_names(self) -> list[str]:
        """Popularity-sorted tag names (count desc, then name)."""
        return sorted(
            self.available_tags.keys(),
            key=lambda name: (-self.available_tags[name], name),
        )

    def mixes_list(self) -> list[Mix]:
        return list(self.mixes.values())

    def clear_projection(self) -> None:
        """Drop projected Catalog + merge bookkeeping (keep data_dir)."""
        self.artists.clear()
        self.mixes.clear()
        self.intents.clear()
        self.sequences.clear()
        self.assignments.clear()
        self.devices.clear()
        self.playheads.clear()
        self.merge_wins.clear()
        self.deleted_artists.clear()
        self.rejected_mix_ids.clear()
        self.rejected_at_by_mix.clear()
        self.played_mix_ids.clear()
        self.skipped_mix_ids.clear()
        self.skipped_at_by_mix.clear()
        self.past_source_intents.clear()
        self.pending_tag_presence.clear()
        self.pending_stars.clear()
        self.pending_last_heard.clear()
        self.pending_sequences.clear()
        self.pending_assignments.clear()
        self.unpaired_device_ids.clear()
        self.cache_holders.clear()
        self.origin_cookie_pool.clear()
        self.focused_intent_id = None
        self.current_release_id = None
        self.listening_mode = "stopped"
        self.available_tags.clear()


def dump_catalog_snapshot(state: CatalogState) -> bytes:
    """Serialize Catalog projection + merge bookkeeping as an opaque versioned blob."""

    def _dt(value: datetime | None) -> str | None:
        return None if value is None else value.isoformat()

    def _merge_win(win: MergeWin) -> list[Any]:
        created_at, device_id, seq, event_id = win
        return [created_at.isoformat(), str(device_id), seq, str(event_id)]

    payload: dict[str, Any] = {
        "projection_version": PROJECTION_VERSION,
        "local_device_id": None
        if state.local_device_id is None
        else str(state.local_device_id),
        "artists": {
            str(k): v.model_dump(mode="json") for k, v in state.artists.items()
        },
        "mixes": {str(k): v.model_dump(mode="json") for k, v in state.mixes.items()},
        "intents": {
            str(k): v.model_dump(mode="json") for k, v in state.intents.items()
        },
        "sequences": {
            str(k): v.model_dump(mode="json") for k, v in state.sequences.items()
        },
        "assignments": {
            f"{intent_id}/{device_id}": assignment.model_dump(mode="json")
            for (intent_id, device_id), assignment in state.assignments.items()
        },
        "devices": {
            str(k): v.model_dump(mode="json") for k, v in state.devices.items()
        },
        "playheads": {
            str(k): v.model_dump(mode="json") for k, v in state.playheads.items()
        },
        "merge_wins": {
            "\x1f".join(key): _merge_win(win) for key, win in state.merge_wins.items()
        },
        "deleted_artists": [str(x) for x in state.deleted_artists],
        "rejected_mix_ids": [str(x) for x in state.rejected_mix_ids],
        "rejected_at_by_mix": {
            str(k): _dt(v) for k, v in state.rejected_at_by_mix.items()
        },
        "played_mix_ids": [str(x) for x in state.played_mix_ids],
        "skipped_mix_ids": [str(x) for x in state.skipped_mix_ids],
        "skipped_at_by_mix": {str(k): _dt(v) for k, v in state.skipped_at_by_mix.items()},
        "past_source_intents": {str(k): str(v) for k, v in state.past_source_intents.items()},
        "pending_tag_presence": {
            str(mix_id): dict(tags)
            for mix_id, tags in state.pending_tag_presence.items()
        },
        "pending_stars": {
            str(k): int(v.value) for k, v in state.pending_stars.items()
        },
        "pending_last_heard": {
            str(k): _dt(v) for k, v in state.pending_last_heard.items()
        },
        "pending_sequences": {
            str(k): v.model_dump(mode="json") for k, v in state.pending_sequences.items()
        },
        "pending_assignments": {
            f"{intent_id}/{device_id}": (
                None if assignment is None else assignment.model_dump(mode="json")
            )
            for (intent_id, device_id), assignment in state.pending_assignments.items()
        },
        "unpaired_device_ids": [str(x) for x in state.unpaired_device_ids],
        "cache_holders": {
            f"{mix_id}/{device_id}": held
            for (mix_id, device_id), held in state.cache_holders.items()
        },
        "origin_cookie_pool": dict(state.origin_cookie_pool),
        "focused_intent_id": None
        if state.focused_intent_id is None
        else str(state.focused_intent_id),
        "current_release_id": None
        if state.current_release_id is None
        else str(state.current_release_id),
        "listening_mode": state.listening_mode,
        "available_tags": {k: int(v) for k, v in state.available_tags.items()},
    }
    return json.dumps(payload, separators=(",", ":"), sort_keys=True).encode("utf-8")


def load_catalog_snapshot(state: CatalogState, blob: bytes) -> None:
    """Replace projected Catalog fields from a snapshot blob (fail-fast on bad data)."""
    raw = json.loads(blob.decode("utf-8"))
    if int(raw.get("projection_version", -1)) != PROJECTION_VERSION:
        raise ValueError("catalog snapshot projection_version mismatch")

    def _parse_dt(value: str | None) -> datetime | None:
        if value is None:
            return None
        return datetime.fromisoformat(value)

    def _parse_merge_win(value: list[Any]) -> MergeWin:
        created_at, device_id, seq, event_id = value
        return (
            datetime.fromisoformat(created_at),
            UUID(device_id),
            int(seq),
            UUID(event_id),
        )

    def _pair_key(raw_key: str) -> tuple[UUID, UUID]:
        intent_id, device_id = raw_key.split("/", 1)
        return UUID(intent_id), UUID(device_id)

    state.clear_projection()
    local = raw.get("local_device_id")
    state.local_device_id = None if local is None else UUID(local)
    state.artists = {
        UUID(k): Artist.model_validate(v) for k, v in raw.get("artists", {}).items()
    }
    state.mixes = {
        UUID(k): Mix.model_validate(v) for k, v in raw.get("mixes", {}).items()
    }
    state.intents = {
        UUID(k): Intent.model_validate(v) for k, v in raw.get("intents", {}).items()
    }
    state.sequences = {
        UUID(k): Sequence.model_validate(v) for k, v in raw.get("sequences", {}).items()
    }
    state.assignments = {
        _pair_key(k): Assignment.model_validate(v)
        for k, v in raw.get("assignments", {}).items()
    }
    state.devices = {
        UUID(k): Device.model_validate(v) for k, v in raw.get("devices", {}).items()
    }
    state.playheads = {
        UUID(k): Playhead.model_validate(v) for k, v in raw.get("playheads", {}).items()
    }
    state.merge_wins = {
        tuple(k.split("\x1f")): _parse_merge_win(v)
        for k, v in raw.get("merge_wins", {}).items()
    }
    state.deleted_artists = {UUID(x) for x in raw.get("deleted_artists", [])}
    state.rejected_mix_ids = {UUID(x) for x in raw.get("rejected_mix_ids", [])}
    state.rejected_at_by_mix = {
        UUID(k): dt
        for k, v in raw.get("rejected_at_by_mix", {}).items()
        if (dt := _parse_dt(v)) is not None
    }
    state.played_mix_ids = {UUID(x) for x in raw.get("played_mix_ids", [])}
    state.skipped_mix_ids = {UUID(x) for x in raw.get("skipped_mix_ids", [])}
    state.skipped_at_by_mix = {
        UUID(k): datetime.fromisoformat(v)
        for k, v in raw.get("skipped_at_by_mix", {}).items()
    }
    state.past_source_intents = {
        UUID(k): UUID(v) for k, v in raw.get("past_source_intents", {}).items()
    }
    state.pending_tag_presence = {
        UUID(mix_id): {str(tag): bool(present) for tag, present in tags.items()}
        for mix_id, tags in raw.get("pending_tag_presence", {}).items()
    }
    state.pending_stars = {
        UUID(k): Stars(int(v)) for k, v in raw.get("pending_stars", {}).items()
    }
    state.pending_last_heard = {
        UUID(k): dt
        for k, v in raw.get("pending_last_heard", {}).items()
        if (dt := _parse_dt(v)) is not None
    }
    state.pending_sequences = {
        UUID(k): Sequence.model_validate(v)
        for k, v in raw.get("pending_sequences", {}).items()
    }
    pending_assignments: dict[tuple[UUID, UUID], Assignment | None] = {}
    for key, value in raw.get("pending_assignments", {}).items():
        pair = _pair_key(key)
        pending_assignments[pair] = (
            None if value is None else Assignment.model_validate(value)
        )
    state.pending_assignments = pending_assignments
    state.unpaired_device_ids = {UUID(x) for x in raw.get("unpaired_device_ids", [])}
    state.cache_holders = {
        _pair_key(k): bool(v) for k, v in raw.get("cache_holders", {}).items()
    }
    state.origin_cookie_pool = {
        str(k): dict(v) for k, v in raw.get("origin_cookie_pool", {}).items()
    }
    focused = raw.get("focused_intent_id")
    state.focused_intent_id = None if focused is None else UUID(focused)
    current = raw.get("current_release_id")
    state.current_release_id = None if current is None else UUID(current)
    state.listening_mode = str(raw.get("listening_mode", "stopped"))
    state.available_tags = {
        str(k): int(v) for k, v in raw.get("available_tags", {}).items()
    }


def _apply_past_source(
    state: CatalogState, event: Event, payload: dict[str, Any], mix_id: UUID
) -> None:
    """Optional `intent_id` on played / skipped: the Intent the Release was retired from."""
    raw = payload.get("intent_id")
    if raw is None:
        return
    if _merge_beats(state, ("past_source", str(mix_id)), event):
        state.past_source_intents[mix_id] = UUID(str(raw))


def apply(
    state: CatalogState,
    event: Event,
    *,
    local_device_id: UUID,
    now: datetime,
) -> tuple[CatalogState, LocalEffects]:
    """Apply one Event to Catalog projection state; return local File/folder effects."""
    effects = LocalEffects()
    payload = event.payload
    if event.type is EventType.DEVICE_PAIRED:
        _apply_device_paired(state, event, payload, local_device_id=local_device_id, now=now)
        return state, effects
    if event.type is EventType.DEVICE_UNPAIRED:
        device_id = UUID(payload["id"])
        if device_id != local_device_id:
            _revoke_peer_in_catalog(state, device_id)
        return state, effects
    if event.type is EventType.DEVICE_RENAMED:
        _apply_device_renamed(state, event, payload)
        return state, effects
    if event.type is EventType.ARTIST_ADDED:
        artist_id = UUID(payload["id"])
        if artist_id not in state.deleted_artists:
            image_url = payload.get("image_url")
            if isinstance(image_url, str):
                image_url = image_url.strip() or None
            else:
                image_url = None
            state.add_artist(
                Artist(
                    id=artist_id,
                    platform=Platform(payload["platform"]),
                    platform_id=payload["platform_id"],
                    name=payload["name"],
                    url=payload["url"],
                    image_url=image_url,
                )
            )
        return state, effects
    if event.type is EventType.ARTIST_UPDATED:
        artist_id = UUID(payload["id"])
        artist = state.artists.get(artist_id)
        if artist is not None:
            if "image_url" in payload:
                image_url = payload.get("image_url")
                if isinstance(image_url, str):
                    image_url = image_url.strip() or None
                else:
                    image_url = None
                artist.image_url = image_url
            name = payload.get("name")
            if isinstance(name, str) and name.strip():
                artist.name = name.strip()
        return state, effects
    if event.type is EventType.ARTIST_DELETED:
        artist_id = UUID(payload["id"])
        state.deleted_artists.add(artist_id)
        removed_mix_ids = state.delete_artist(artist_id)
        effects.delete_files.extend(removed_mix_ids)
        _strip_mix_ids_from_sequences_and_assignments(state, set(removed_mix_ids))
        _strip_deleted_artist_from_intents(state, event, artist_id, effects)
        return state, effects
    if event.type is EventType.MIX_ADDED:
        _apply_mix_added(state, payload)
        return state, effects
    if event.type is EventType.MIX_TAG_ADDED:
        mix_id = UUID(payload["mix_id"])
        tag = _normalize_tag(str(payload["tag"]))
        _set_mix_tag_presence(state, mix_id, tag, True, event)
        return state, effects
    if event.type is EventType.MIX_TAG_REMOVED:
        mix_id = UUID(payload["mix_id"])
        tag = _normalize_tag(str(payload["tag"]))
        _set_mix_tag_presence(state, mix_id, tag, False, event)
        return state, effects
    if event.type is EventType.MIX_TAGGED:
        mix_id = UUID(payload["mix_id"])
        if not _merge_beats(state, ("mix_tagged", str(mix_id)), event):
            return state, effects
        desired = Mix.normalize_tags(list(payload["tags"]))
        desired_set = set(desired)
        universe = _known_tags_for_mix(state, mix_id) | desired_set
        for tag in sorted(universe):
            _set_mix_tag_presence(state, mix_id, tag, tag in desired_set, event)
        return state, effects
    if event.type is EventType.MIX_RATED:
        mix_id = UUID(payload["mix_id"])
        if not _merge_beats(state, ("stars", str(mix_id)), event):
            return state, effects
        stars = Stars(int(payload["stars"]))
        state.pending_stars[mix_id] = stars
        mix = state.mixes.get(mix_id)
        if mix is not None:
            state.add_mix(mix.model_copy(update={"stars": stars}))
        return state, effects
    if event.type is EventType.MIX_REJECTED:
        mix_id = UUID(payload["mix_id"])
        if not _merge_beats(state, ("reject", str(mix_id)), event):
            return state, effects
        state.rejected_mix_ids.add(mix_id)
        state.rejected_at_by_mix[mix_id] = event.created_at
        mix = state.mixes.get(mix_id)
        if mix is not None:
            state.add_mix(
                mix.model_copy(
                    update={"rejected": True, "rejected_at": event.created_at}
                )
            )
        # File byte deletion waits for Soft → Hard (agent-local schedule).
        return state, effects
    if event.type is EventType.MIX_UNREJECTED:
        mix_id = UUID(payload["mix_id"])
        if not _merge_beats(state, ("reject", str(mix_id)), event):
            return state, effects
        state.rejected_mix_ids.discard(mix_id)
        state.rejected_at_by_mix.pop(mix_id, None)
        mix = state.mixes.get(mix_id)
        if mix is not None:
            state.add_mix(
                mix.model_copy(update={"rejected": False, "rejected_at": None})
            )
        return state, effects
    if event.type is EventType.INTENT_UPSERTED:
        _apply_intent_upserted(state, event, payload)
        return state, effects
    if event.type is EventType.INTENT_DELETED:
        intent_id = UUID(payload["id"])
        if not _merge_beats(state, ("intent", str(intent_id)), event):
            return state, effects
        state.delete_intent(intent_id)
        state.pending_sequences.pop(intent_id, None)
        for key in [k for k in state.pending_assignments if k[0] == intent_id]:
            del state.pending_assignments[key]
        effects.remove_intent_folders.append(intent_id)
        return state, effects
    if event.type is EventType.SEQUENCE_BUILT:
        intent_id = UUID(payload["intent_id"])
        if not _merge_beats(state, ("sequence", str(intent_id)), event):
            return state, effects
        sequence = _sequence_without_unknown_mixes(
            Sequence(
                intent_id=intent_id,
                entries=[
                    SequenceEntry(
                        mix_id=UUID(entry["mix_id"]),
                        position=int(entry["position"]),
                        bucket=_bucket_from_payload(entry["bucket"]),
                    )
                    for entry in payload["entries"]
                ],
            ),
            state.mixes,
        )
        if intent_id not in state.intents:
            state.pending_sequences[intent_id] = sequence
            return state, effects
        state.set_sequence(sequence)
        return state, effects
    if event.type is EventType.ASSIGNMENT_SET:
        intent_id = UUID(payload["intent_id"])
        device_id = UUID(payload["device_id"])
        if device_id in state.unpaired_device_ids:
            state.clear_assignment(intent_id, device_id)
            state.pending_assignments.pop((intent_id, device_id), None)
            return state, effects
        if not _merge_beats(state, ("assignment", str(intent_id), str(device_id)), event):
            return state, effects
        assignment = _assignment_without_unknown_mixes(
            Assignment(
                intent_id=intent_id,
                device_id=device_id,
                mix_ids=[UUID(mix_id) for mix_id in payload["mix_ids"]],
                budget_seconds=int(payload["budget_seconds"]),
            ),
            state.mixes,
        )
        if intent_id not in state.intents:
            state.pending_assignments[(intent_id, device_id)] = assignment
            return state, effects
        state.set_assignment(assignment)
        return state, effects
    if event.type is EventType.ASSIGNMENT_CLEARED:
        intent_id = UUID(payload["intent_id"])
        device_id = UUID(payload["device_id"])
        if not _merge_beats(state, ("assignment", str(intent_id), str(device_id)), event):
            return state, effects
        if intent_id not in state.intents:
            state.pending_assignments[(intent_id, device_id)] = None
            return state, effects
        state.clear_assignment(intent_id, device_id)
        return state, effects
    if event.type is EventType.PLAYHEAD:
        mix_id = UUID(payload["mix_id"])
        position = float(payload["position_seconds"])
        existing = state.playheads.get(mix_id)
        if not _playhead_should_apply(state, existing, event, position):
            return state, effects
        state.set_playhead(
            Playhead(
                mix_id=mix_id,
                device_id=event.device_id,
                position_seconds=position,
                updated_at=event.created_at,
            )
        )
        return state, effects
    # Played / Skipped are sticky until a later `past_cleared` (Previous-restore) beats them:
    # last-by author time per Release and flag (same keys as the Rust projection).
    if event.type is EventType.PLAYED:
        mix_id = UUID(payload["mix_id"])
        if _merge_beats(state, ("played", str(mix_id)), event):
            state.played_mix_ids.add(mix_id)
            mix = state.mixes.get(mix_id)
            if mix is not None and not mix.played:
                state.add_mix(mix.model_copy(update={"played": True}))
        _apply_past_source(state, event, payload, mix_id)
        return state, effects
    if event.type is EventType.SKIPPED:
        mix_id = UUID(payload["mix_id"])
        if _merge_beats(state, ("skipped", str(mix_id)), event):
            state.skipped_mix_ids.add(mix_id)
            state.skipped_at_by_mix[mix_id] = event.created_at
            mix = state.mixes.get(mix_id)
            if mix is not None and not mix.skipped:
                state.add_mix(mix.model_copy(update={"skipped": True}))
        _apply_past_source(state, event, payload, mix_id)
        return state, effects
    if event.type is EventType.PAST_CLEARED:
        mix_id = UUID(payload["mix_id"])
        if _merge_beats(state, ("played", str(mix_id)), event):
            state.played_mix_ids.discard(mix_id)
            mix = state.mixes.get(mix_id)
            if mix is not None and mix.played:
                state.add_mix(mix.model_copy(update={"played": False}))
        if _merge_beats(state, ("skipped", str(mix_id)), event):
            state.skipped_mix_ids.discard(mix_id)
            state.skipped_at_by_mix.pop(mix_id, None)
            mix = state.mixes.get(mix_id)
            if mix is not None and mix.skipped:
                state.add_mix(mix.model_copy(update={"skipped": False}))
        return state, effects
    if event.type is EventType.LAST_HEARD:
        mix_id = UUID(payload["mix_id"])
        if not _merge_beats(state, ("last_heard", str(mix_id)), event):
            return state, effects
        heard_at = event.created_at
        state.pending_last_heard[mix_id] = heard_at
        mix = state.mixes.get(mix_id)
        if mix is not None:
            state.add_mix(mix.model_copy(update={"last_heard_at": heard_at}))
        return state, effects
    if event.type is EventType.RELEASE_CACHED:
        _apply_cache_presence(state, event, held=True)
        return state, effects
    if event.type is EventType.RELEASE_UNCACHED:
        _apply_cache_presence(state, event, held=False)
        return state, effects
    if event.type is EventType.ORIGIN_COOKIES_SET:
        _apply_origin_cookies_set(state, event)
        return state, effects
    if event.type is EventType.FOCUSED_INTENT_SET:
        intent_id = UUID(str(payload["intent_id"]))
        if _merge_beats(state, ("focused_intent",), event):
            state.focused_intent_id = intent_id
        return state, effects
    if event.type is EventType.CURRENT_RELEASE_SET:
        raw_mix = payload["mix_id"]
        mix_id = None if raw_mix is None else UUID(str(raw_mix))
        if _merge_beats(state, ("current_release",), event):
            state.current_release_id = mix_id
        return state, effects
    if event.type is EventType.LISTENING_MODE_SET:
        mode = payload["mode"]
        if mode not in _LISTENING_MODES:
            raise ValueError(f"unknown listening mode {mode!r}")
        if _merge_beats(state, ("listening_mode",), event):
            state.listening_mode = mode
        return state, effects
    return state, effects


def _apply_cache_presence(state: CatalogState, event: Event, *, held: bool) -> None:
    mix_id = UUID(event.payload["mix_id"])
    holder = event.device_id
    if not _merge_beats(state, ("cache_holder", str(mix_id), str(holder)), event):
        return
    state.cache_holders[(mix_id, holder)] = held


_ORIGIN_COOKIE_POOL_CAP = 5


def _apply_origin_cookies_set(state: CatalogState, event: Event) -> None:
    payload = event.payload
    cookie_hash = str(payload.get("hash", ""))
    if not cookie_hash:
        raise ValueError("origin_cookies_set hash must be non-empty")
    netscape = str(payload.get("netscape", ""))
    if not netscape:
        raise ValueError("origin_cookies_set netscape must be non-empty")
    kind = str(payload.get("kind", ""))
    if kind != "youtube":
        raise ValueError(f"origin_cookies_set kind must be youtube, got {kind!r}")
    if not _merge_beats(state, ("origin_cookie", cookie_hash), event):
        return
    entry: dict[str, Any] = {
        "netscape": netscape,
        "source_device_id": str(event.device_id),
        "author_time": event.created_at.isoformat(),
    }
    browser = str(payload.get("browser") or "").strip()
    if browser:
        entry["browser"] = browser
    user_agent = str(payload.get("user_agent") or "").strip()
    if user_agent:
        entry["user_agent"] = user_agent
    state.origin_cookie_pool[cookie_hash] = entry
    while len(state.origin_cookie_pool) > _ORIGIN_COOKIE_POOL_CAP:
        oldest = min(
            state.origin_cookie_pool.items(),
            key=lambda item: (item[1]["author_time"], item[0]),
        )[0]
        del state.origin_cookie_pool[oldest]


def replay(
    state: CatalogState,
    events: list[Event],
    *,
    local_device_id: UUID,
    now: datetime,
) -> tuple[CatalogState, LocalEffects]:
    """Apply many Events in order; accumulate local effects."""
    combined = LocalEffects()
    for event in events:
        state, effects = apply(
            state, event, local_device_id=local_device_id, now=now
        )
        combined.delete_files.extend(effects.delete_files)
        combined.remove_intent_folders.extend(effects.remove_intent_folders)
    return state, combined


def _normalize_tag(tag: str) -> str:
    return tag.strip().lower()


def _known_tags_for_mix(state: CatalogState, mix_id: UUID) -> set[str]:
    known: set[str] = set()
    mix = state.mixes.get(mix_id)
    if mix is not None:
        known.update(mix.tags)
    pending = state.pending_tag_presence.get(mix_id)
    if pending is not None:
        known.update(pending.keys())
    return known


def _adjust_available_tag(state: CatalogState, tag: str, delta: int) -> None:
    if not tag or delta == 0:
        return
    next_count = state.available_tags.get(tag, 0) + delta
    if next_count <= 0:
        state.available_tags.pop(tag, None)
    else:
        state.available_tags[tag] = next_count


def _replace_mix_tags_in_available(
    state: CatalogState, old_tags: list[str], new_tags: list[str]
) -> None:
    old_set = set(old_tags)
    new_set = set(new_tags)
    for tag in old_set - new_set:
        _adjust_available_tag(state, tag, -1)
    for tag in new_set - old_set:
        _adjust_available_tag(state, tag, 1)


def _forget_mix_tags_in_available(state: CatalogState, tags: list[str]) -> None:
    for tag in tags:
        _adjust_available_tag(state, tag, -1)


def _set_mix_tag_presence(
    state: CatalogState,
    mix_id: UUID,
    tag: str,
    present: bool,
    event: Event,
) -> None:
    if not tag:
        return
    if not _merge_beats(state, ("mix_tag", str(mix_id), tag), event):
        return
    bucket = state.pending_tag_presence.setdefault(mix_id, {})
    bucket[tag] = present
    mix = state.mixes.get(mix_id)
    if mix is None:
        return
    had = tag in mix.tags
    tag_set = set(mix.tags)
    if present:
        tag_set.add(tag)
    else:
        tag_set.discard(tag)
    # Sorted for deterministic Catalog regardless of Event apply order.
    state.add_mix(mix.model_copy(update={"tags": Mix.normalize_tags(sorted(tag_set))}))
    if present and not had:
        _adjust_available_tag(state, tag, 1)
    elif not present and had:
        _adjust_available_tag(state, tag, -1)


def _merge_win_for(event: Event) -> MergeWin:
    return (event.created_at, event.device_id, int(event.seq), event.id)


def _merge_beats(state: CatalogState, key: MergeKey, event: Event) -> bool:
    """Last-by author time, then (device_id, seq, event.id)."""
    incoming = _merge_win_for(event)
    current = state.merge_wins.get(key)
    if current is None or incoming > current:
        state.merge_wins[key] = incoming
        return True
    return False


def _playhead_should_apply(
    state: CatalogState,
    existing: Playhead | None,
    event: Event,
    position: float,
) -> bool:
    """Playhead merge: same-Device causal LWW; cross-Device hybrid conflict rule.

    Same Device (``existing.device_id == event.device_id``): later author time /
    seq wins — rewinds (Stop → 0, seek back) are accepted. The near-window
    higher-position rule applies only when two Devices conflict.
    """
    key: MergeKey = ("playhead", str(event.payload["mix_id"]))
    incoming = _merge_win_for(event)
    if existing is None:
        state.merge_wins[key] = incoming
        return True
    if existing.device_id == event.device_id:
        if event.created_at > existing.updated_at:
            state.merge_wins[key] = incoming
            return True
        if event.created_at < existing.updated_at:
            return False
        return _merge_beats(state, key, event)
    delta = abs((event.created_at - existing.updated_at).total_seconds())
    if delta <= PLAYHEAD_NEAR_SECONDS:
        if position > existing.position_seconds:
            state.merge_wins[key] = incoming
            return True
        if position < existing.position_seconds:
            return False
        # Equal position: later author time, else last-by-(device_id, seq, event.id).
        if event.created_at > existing.updated_at:
            state.merge_wins[key] = incoming
            return True
        if event.created_at < existing.updated_at:
            return False
        return _merge_beats(state, key, event)
    if event.created_at > existing.updated_at:
        state.merge_wins[key] = incoming
        return True
    if event.created_at < existing.updated_at:
        return False
    return _merge_beats(state, key, event)


def _flush_pending_intent_projection(state: CatalogState, intent_id: UUID) -> None:
    """Apply buffered Sequence/Assignment after Intent upsert wins."""
    sequence = state.pending_sequences.pop(intent_id, None)
    if sequence is not None:
        state.set_sequence(_sequence_without_unknown_mixes(sequence, state.mixes))
    for key, assignment in list(state.pending_assignments.items()):
        if key[0] != intent_id:
            continue
        del state.pending_assignments[key]
        if assignment is None:
            state.clear_assignment(intent_id, key[1])
        else:
            state.set_assignment(
                _assignment_without_unknown_mixes(assignment, state.mixes)
            )


def _sequence_without_unknown_mixes(
    sequence: Sequence,
    mixes: dict[UUID, Mix],
) -> Sequence:
    """Drop Sequence entries whose Release is not in Catalog; renumber positions."""
    kept = [entry for entry in sequence.entries if entry.mix_id in mixes]
    if len(kept) == len(sequence.entries) and all(
        entry.position == index for index, entry in enumerate(kept)
    ):
        return sequence
    return sequence.model_copy(
        update={
            "entries": [
                entry.model_copy(update={"position": index})
                for index, entry in enumerate(kept)
            ]
        }
    )


def _assignment_without_unknown_mixes(
    assignment: Assignment,
    mixes: dict[UUID, Mix],
) -> Assignment:
    """Drop Assignment mix_ids whose Release is not in Catalog."""
    kept = [mix_id for mix_id in assignment.mix_ids if mix_id in mixes]
    if kept == assignment.mix_ids:
        return assignment
    return assignment.model_copy(update={"mix_ids": kept})


def _strip_mix_ids_from_sequences_and_assignments(
    state: CatalogState,
    removed: set[UUID],
) -> None:
    """Remove deleted Release ids from every Sequence and Assignment (incl. pending)."""
    if not removed:
        return
    for intent_id, sequence in list(state.sequences.items()):
        cleaned = _sequence_excluding_mix_ids(sequence, removed)
        if cleaned is not sequence:
            state.set_sequence(cleaned)
    for key, sequence in list(state.pending_sequences.items()):
        cleaned = _sequence_excluding_mix_ids(sequence, removed)
        if cleaned is not sequence:
            state.pending_sequences[key] = cleaned
    for key, assignment in list(state.assignments.items()):
        cleaned = _assignment_excluding_mix_ids(assignment, removed)
        if cleaned is not assignment:
            state.set_assignment(cleaned)
    for key, assignment in list(state.pending_assignments.items()):
        if assignment is None:
            continue
        cleaned = _assignment_excluding_mix_ids(assignment, removed)
        if cleaned is not assignment:
            state.pending_assignments[key] = cleaned


def _sequence_excluding_mix_ids(
    sequence: Sequence,
    removed: set[UUID],
) -> Sequence:
    kept = [entry for entry in sequence.entries if entry.mix_id not in removed]
    if len(kept) == len(sequence.entries):
        return sequence
    return sequence.model_copy(
        update={
            "entries": [
                entry.model_copy(update={"position": index})
                for index, entry in enumerate(kept)
            ]
        }
    )


def _assignment_excluding_mix_ids(
    assignment: Assignment,
    removed: set[UUID],
) -> Assignment:
    kept = [mix_id for mix_id in assignment.mix_ids if mix_id not in removed]
    if kept == assignment.mix_ids:
        return assignment
    return assignment.model_copy(update={"mix_ids": kept})


def _strip_deleted_artist_from_intents(
    state: CatalogState,
    event: Event,
    artist_id: UUID,
    effects: LocalEffects,
) -> None:
    """Drop deleted artist from intent filters; remove artistless intents.

    When the last ``artist_ids`` entry is removed, delete the intent and advance
    the intent merge beat with this artist-delete event so an older
    ``INTENT_UPSERTED`` cannot resurrect it. Multi-artist intents keep the
    remaining ids (no merge-beat change).
    """
    for intent in list(state.intents.values()):
        if artist_id not in intent.artist_ids:
            continue
        remaining = [aid for aid in intent.artist_ids if aid != artist_id]
        if remaining:
            state.upsert_intent(intent.model_copy(update={"artist_ids": remaining}))
            continue
        _merge_beats(state, ("intent", str(intent.id)), event)
        state.delete_intent(intent.id)
        state.pending_sequences.pop(intent.id, None)
        for key in [k for k in state.pending_assignments if k[0] == intent.id]:
            del state.pending_assignments[key]
        effects.remove_intent_folders.append(intent.id)


def _apply_device_paired(
    state: CatalogState,
    event: Event,
    payload: dict[str, Any],
    *,
    local_device_id: UUID,
    now: datetime,
) -> None:
    device_id = UUID(payload["id"])
    if device_id == local_device_id:
        return
    if device_id in state.unpaired_device_ids:
        # Only a local re-pair (QR / short code) may restore trust.
        if event.device_id != local_device_id:
            return
        state.unpaired_device_ids.discard(device_id)
    public_key_pem = payload["public_key_pem"]
    existing = state.devices.get(device_id)
    if existing is None and any(
        d.public_key_pem == public_key_pem for d in state.devices.values()
    ):
        return
    tls_fp = payload.get("tls_cert_fingerprint")
    tls_pem = payload.get("tls_cert_pem")
    if isinstance(tls_fp, str) and tls_fp:
        pinned_fp: str | None = tls_fp
    elif existing is not None:
        pinned_fp = existing.tls_cert_fingerprint
    else:
        pinned_fp = None
    if isinstance(tls_pem, str) and tls_pem:
        pinned_pem: str | None = tls_pem
    elif existing is not None:
        pinned_pem = existing.tls_cert_pem
    else:
        pinned_pem = None
    # Idempotent upsert by device id (and by public key when already trusted).
    state.add_device(
        Device(
            id=device_id if existing is None else existing.id,
            name=payload["name"],
            public_key_pem=public_key_pem,
            priority=int(payload.get("priority", 100)),
            paired_at=(existing.paired_at if existing is not None else now),
            tls_cert_fingerprint=pinned_fp,
            tls_cert_pem=pinned_pem,
        )
    )


def _apply_device_renamed(
    state: CatalogState,
    event: Event,
    payload: dict[str, Any],
) -> None:
    """Self-rename: author may change only their own display name (ids/keys untouched)."""
    device_id = UUID(payload["id"])
    if event.device_id != device_id:
        return
    name = str(payload.get("name", "")).strip()
    if not name:
        return
    existing = state.devices.get(device_id)
    if existing is None:
        return
    state.add_device(existing.model_copy(update={"name": name}))


def _revoke_peer_in_catalog(state: CatalogState, device_id: UUID) -> None:
    """Drop trust and hours/assignments for a Peer; Catalog rows stay.

    Unknown-author buffer clearing is CatalogJournal policy, not projection state.
    """
    state.unpaired_device_ids.add(device_id)
    state.remove_device(device_id)
    for intent in list(state.intents.values()):
        if any(dh.device_id == device_id for dh in intent.device_hours):
            remaining = [dh for dh in intent.device_hours if dh.device_id != device_id]
            state.upsert_intent(intent.model_copy(update={"device_hours": remaining}))
        state.clear_assignment(intent.id, device_id)
    for key in [k for k in state.pending_assignments if k[1] == device_id]:
        del state.pending_assignments[key]
    for key in [k for k in state.cache_holders if k[1] == device_id]:
        del state.cache_holders[key]


def _apply_mix_added(state: CatalogState, payload: dict[str, Any]) -> None:
    decoded = decode_mix_added(payload)
    if decoded.artist_id in state.deleted_artists:
        return
    mix_id = decoded.id
    existing = state.mixes.get(mix_id)
    tags = list(existing.tags) if existing is not None else []
    stars = existing.stars if existing is not None else None
    if mix_id in state.pending_tag_presence:
        pending = state.pending_tag_presence[mix_id]
        tags = Mix.normalize_tags(sorted(t for t, present in pending.items() if present))
    if mix_id in state.pending_stars:
        stars = state.pending_stars[mix_id]
    mix = decoded.model_copy(
        update={
            "tags": tags,
            "stars": stars,
            "rejected": (
                True
                if mix_id in state.rejected_mix_ids
                else (existing.rejected if existing is not None else False)
            ),
            "rejected_at": (
                state.rejected_at_by_mix.get(mix_id)
                if mix_id in state.rejected_mix_ids
                else (
                    existing.rejected_at
                    if existing is not None and existing.rejected
                    else None
                )
            ),
            # The sets are the truth: `past_cleared` removes from them.
            "played": mix_id in state.played_mix_ids,
            "skipped": mix_id in state.skipped_mix_ids,
            "last_heard_at": (
                state.pending_last_heard.get(mix_id)
                if mix_id in state.pending_last_heard
                else (existing.last_heard_at if existing is not None else None)
            ),
        }
    )
    state.add_mix(mix)


def _apply_intent_upserted(
    state: CatalogState, event: Event, payload: dict[str, Any]
) -> None:
    intent_id = UUID(payload["id"])
    meta_wins = _merge_beats(state, ("intent", str(intent_id)), event)
    existing = state.intents.get(intent_id)
    hours_map: dict[UUID, DeviceHours] = {
        dh.device_id: dh for dh in (existing.device_hours if existing else [])
    }
    hours_changed = False
    for raw in payload.get("device_hours") or []:
        device_id = UUID(raw["device_id"])
        if device_id in state.unpaired_device_ids:
            continue
        if not _merge_beats(
            state, ("intent_hours", str(intent_id), str(device_id)), event
        ):
            continue
        hours_map[device_id] = DeviceHours(
            device_id=device_id,
            budget_seconds=int(raw["budget_seconds"]),
            expires_at=(
                _as_naive_utc(datetime.fromisoformat(raw["expires_at"]))
                if raw.get("expires_at")
                else None
            ),
        )
        hours_changed = True
    for raw_cleared in payload.get("cleared_device_ids") or []:
        device_id = UUID(raw_cleared)
        if not _merge_beats(
            state, ("intent_hours", str(intent_id), str(device_id)), event
        ):
            continue
        if hours_map.pop(device_id, None) is not None:
            hours_changed = True
    for unpaired_id in list(hours_map):
        if unpaired_id in state.unpaired_device_ids:
            hours_map.pop(unpaired_id, None)
            hours_changed = True
    merged_hours = list(hours_map.values())
    if meta_wins:
        intent = decode_intent(payload).model_copy(
            update={"device_hours": merged_hours}
        )
        cleaned_artists = [
            artist_id
            for artist_id in intent.artist_ids
            if artist_id not in state.deleted_artists
        ]
        if cleaned_artists != list(intent.artist_ids):
            intent = intent.model_copy(update={"artist_ids": cleaned_artists})
        state.upsert_intent(intent)
        _flush_pending_intent_projection(state, intent_id)
    elif existing is not None and hours_changed:
        state.upsert_intent(existing.model_copy(update={"device_hours": merged_hours}))


def _as_naive_utc(dt: datetime | None) -> datetime | None:
    """Normalize to naive UTC so compares match ``datetime.utcnow`` clocks."""
    if dt is None:
        return None
    if dt.tzinfo is None:
        return dt
    return dt.astimezone(UTC).replace(tzinfo=None)


def _bucket_from_payload(raw: str) -> StarBucket:
    # Older sequences stored unrated+1★+2★ as "rest".
    if raw == "rest":
        return StarBucket.UNRATED
    return StarBucket(raw)
