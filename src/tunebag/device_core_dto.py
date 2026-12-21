"""Shared JSON DTO builders for companion REST and Device core bridge."""

from __future__ import annotations

from typing import TYPE_CHECKING, Any
from uuid import UUID

from tunebag.domain import Artist, Mix
from tunebag.title_display import display_title

if TYPE_CHECKING:
    from tunebag.agent import DeviceAgent


def mix_row(
    mix: Mix, artists_by_id: dict[UUID, Artist], *, has_cover: bool
) -> dict[str, Any]:
    """Serialize a Release for Catalog JSON responses."""
    artist = artists_by_id.get(mix.artist_id)
    artist_name = artist.name if artist is not None else "Unknown"
    return {
        "id": str(mix.id),
        "artist_id": str(mix.artist_id),
        "artist": artist_name,
        "artist_url": artist.url if artist is not None else None,
        "platform": mix.platform.value,
        "title": display_title(mix.title, artist=artist_name),
        "url": mix.url,
        "duration_seconds": mix.duration_seconds,
        "size_bytes": mix.size_bytes,
        "release_year": mix.release_year,
        "tags": mix.tags,
        "stars": int(mix.stars) if mix.stars is not None else None,
        "played": mix.played,
        "skipped": mix.skipped,
        "rejected": mix.rejected,
        "rejected_at": (
            mix.rejected_at.isoformat() if mix.rejected_at is not None else None
        ),
        "last_heard_at": (
            mix.last_heard_at.isoformat() if mix.last_heard_at is not None else None
        ),
        "has_cover": has_cover,
    }


def hours_json(dh: Any) -> dict[str, Any]:
    return {
        "device_id": str(dh.device_id),
        "budget_seconds": dh.budget_seconds,
        "expires_at": dh.expires_at.isoformat() if dh.expires_at else None,
    }


def intent_coverage(agent: DeviceAgent, intent_id: UUID) -> list[dict[str, Any]]:
    """Per-device Assignment coverage for collapsed Intents rows (Shell parity)."""
    mixes = {mix.id: mix for mix in agent.mixes()}
    rows: list[dict[str, Any]] = []
    for (iid, _device_id), assignment in agent.catalog.assignments.items():
        if iid != intent_id:
            continue
        assigned_seconds = sum(
            (mixes[mid].duration_seconds if mid in mixes else 0)
            for mid in assignment.mix_ids
        )
        rows.append(
            {
                "device_id": str(assignment.device_id),
                "mix_count": len(assignment.mix_ids),
                "assigned_seconds": assigned_seconds,
            }
        )
    return rows


def intent_row(
    intent: Any, *, agent: DeviceAgent | None = None
) -> dict[str, Any]:
    row = {
        "id": str(intent.id),
        "name": intent.name,
        "tags": intent.tags,
        "artist_ids": [str(artist_id) for artist_id in intent.artist_ids],
        "platforms": [platform.value for platform in intent.platforms],
        "distribution": intent.distribution.model_dump(),
        "seed": intent.seed,
        "device_hours": [hours_json(dh) for dh in intent.device_hours],
        "adhoc": bool(getattr(intent, "adhoc", False)),
    }
    if agent is not None:
        row["coverage"] = intent_coverage(agent, intent.id)
    return row


def intents_snapshot(agent: DeviceAgent) -> dict[str, Any]:
    return {
        "intents": [
            intent_row(intent, agent=agent) for intent in agent.intents()
        ],
        "devices": [
            {"id": str(device.id), "name": device.name}
            for device in agent.catalog.devices.values()
        ],
    }


def artists_snapshot(agent: DeviceAgent) -> dict[str, Any]:
    mixes = agent.mixes()
    return {
        "artists": [
            {
                "id": str(artist.id),
                "name": artist.name,
                "url": artist.url,
                "platform": artist.platform.value,
                "mixes": sum(1 for m in mixes if m.artist_id == artist.id),
                "rejected_mixes": sum(
                    1 for m in mixes if m.artist_id == artist.id and m.rejected
                ),
                "has_image": agent.has_local_cover(artist.id) or bool(artist.image_url),
            }
            for artist in agent.artists()
        ]
    }


def intent_sequence_snapshot(agent: DeviceAgent, intent_id: UUID) -> dict[str, Any]:
    sequence = agent.sequence(intent_id)
    if sequence is None:
        raise KeyError(f"sequence not found for intent {intent_id}")
    mix_by_id = {mix.id: mix for mix in agent.mixes()}
    artists_by_id = {a.id: a for a in agent.artists()}
    local_ids, downloads, now = agent.cache_ui_snapshot()
    local = agent.assignment(intent_id)
    assigned_ids = set(local.mix_ids) if local is not None else set()

    def _entry_fields(entry: Any) -> dict[str, Any]:
        in_local_assignment = entry.mix_id in assigned_ids
        mix = mix_by_id.get(entry.mix_id)
        if mix is None:
            return {
                "artist": None,
                "artist_url": None,
                "title": None,
                "url": None,
                "platform": None,
                "duration_seconds": None,
                "release_year": None,
                "has_cover": False,
                "cache_status": "pending" if in_local_assignment else "later",
                "rejected": False,
                "soft_rejected": False,
            }
        artist = artists_by_id.get(mix.artist_id)
        artist_name = artist.name if artist is not None else "Unknown"
        return {
            "artist": artist_name,
            "artist_url": artist.url if artist is not None else None,
            "title": display_title(mix.title, artist=artist_name),
            "url": mix.url,
            "platform": mix.platform.value,
            "duration_seconds": mix.duration_seconds,
            "release_year": mix.release_year,
            "has_cover": agent.has_cover(entry.mix_id),
            **agent.release_cache_ui_fields(
                mix,
                local_ids=local_ids,
                downloads=downloads,
                now=now,
                in_local_assignment=in_local_assignment,
            ),
        }

    device_names = {
        device.id: device.name for device in agent.catalog.devices.values()
    }
    assignments = [
        assignment
        for (iid, _device_id), assignment in agent.catalog.assignments.items()
        if iid == intent_id
    ]
    return {
        "intent_id": str(sequence.intent_id),
        "entries": [
            {
                "mix_id": str(entry.mix_id),
                "position": entry.position,
                "bucket": entry.bucket.value,
                **_entry_fields(entry),
            }
            for entry in sequence.entries
        ],
        "assignment": (
            {
                "device_id": str(local.device_id),
                "device_name": device_names.get(local.device_id),
                "mix_ids": [str(mix_id) for mix_id in local.mix_ids],
                "budget_seconds": local.budget_seconds,
            }
            if local is not None
            else None
        ),
        "assignments": [
            {
                "device_id": str(assignment.device_id),
                "device_name": device_names.get(assignment.device_id),
                "mix_ids": [str(mix_id) for mix_id in assignment.mix_ids],
                "budget_seconds": assignment.budget_seconds,
            }
            for assignment in assignments
        ],
    }