"""Short human lines for Activity / Event feed rows."""

from __future__ import annotations

from typing import Any
from uuid import UUID

from tunebag.events import Event, EventType
from tunebag.projection import CatalogState


def _as_uuid(raw: Any) -> UUID | None:
    if raw is None:
        return None
    try:
        return UUID(str(raw))
    except (TypeError, ValueError):
        return None


def _mix_label(catalog: CatalogState, mix_id: Any) -> str | None:
    mid = _as_uuid(mix_id)
    if mid is None:
        return None
    mix = catalog.mixes.get(mid)
    if mix is None:
        return str(mid)[:8]
    artist = catalog.artists.get(mix.artist_id)
    if artist is not None and artist.name:
        return f"{artist.name} – {mix.title}"
    return mix.title


def _intent_label(catalog: CatalogState, intent_id: Any, payload: dict[str, Any]) -> str:
    name = payload.get("name")
    if isinstance(name, str) and name.strip():
        return name.strip()
    iid = _as_uuid(intent_id)
    if iid is not None:
        intent = catalog.intents.get(iid)
        if intent is not None:
            return intent.name
        return str(iid)[:8]
    return "intent"


def event_source_name(catalog: CatalogState, device_id: UUID) -> str:
    """Human author label for an Event's ``device_id`` (Activity source column)."""
    device = catalog.devices.get(device_id)
    if device is not None and device.name:
        return device.name
    return str(device_id)[:8]


def _device_label(catalog: CatalogState, payload: dict[str, Any], device_id: Any) -> str:
    name = payload.get("name")
    if isinstance(name, str) and name.strip():
        return name.strip()
    did = _as_uuid(device_id) or _as_uuid(payload.get("device_id"))
    if did is not None:
        return event_source_name(catalog, did)
    return "device"


def summarize_event(event: Event, catalog: CatalogState) -> str:
    """One-line Activity summary for a catalog Event."""
    payload = event.payload if isinstance(event.payload, dict) else {}
    mix = _mix_label(catalog, payload.get("mix_id"))
    t = event.type

    if t is EventType.ARTIST_ADDED:
        name = payload.get("name") or payload.get("url") or "artist"
        return f"Artist added — {name}"
    if t is EventType.ARTIST_UPDATED:
        name = payload.get("name")
        aid = payload.get("id")
        label = name or (str(aid)[:8] if aid else "artist")
        return f"Artist updated — {label}"
    if t is EventType.ARTIST_DELETED:
        name = payload.get("name")
        aid = _as_uuid(payload.get("artist_id") or payload.get("id"))
        label = name or (str(aid)[:8] if aid else "artist")
        return f"Artist deleted — {label}"
    if t is EventType.MIX_ADDED:
        title = payload.get("title") or mix or "release"
        return f"Added — {title}"
    if t is EventType.MIX_TAGGED:
        tags = payload.get("tags")
        tag_s = ", ".join(str(x) for x in tags) if isinstance(tags, list) else ""
        base = mix or "release"
        return f"Tagged — {base}" + (f" ({tag_s})" if tag_s else "")
    if t is EventType.MIX_TAG_ADDED:
        tag = payload.get("tag") or ""
        base = mix or "release"
        return f"Tag +{tag} — {base}" if tag else f"Tag added — {base}"
    if t is EventType.MIX_TAG_REMOVED:
        tag = payload.get("tag") or ""
        base = mix or "release"
        return f"Tag −{tag} — {base}" if tag else f"Tag removed — {base}"
    if t is EventType.MIX_RATED:
        stars = payload.get("stars")
        star_s = f"{stars}★" if stars is not None else "rated"
        base = mix or "release"
        return f"Rated {star_s} — {base}"
    if t is EventType.MIX_REJECTED:
        return f"Rejected — {mix or 'release'}"
    if t is EventType.MIX_UNREJECTED:
        return f"Un-rejected — {mix or 'release'}"
    if t is EventType.INTENT_UPSERTED:
        return f"Intent — {_intent_label(catalog, payload.get('id') or payload.get('intent_id'), payload)}"
    if t is EventType.INTENT_DELETED:
        return f"Intent deleted — {_intent_label(catalog, payload.get('intent_id') or payload.get('id'), payload)}"
    if t is EventType.SEQUENCE_BUILT:
        return f"Sequence — {_intent_label(catalog, payload.get('intent_id'), payload)}"
    if t is EventType.ASSIGNMENT_SET:
        return f"Assignment set — {mix or 'release'}"
    if t is EventType.ASSIGNMENT_CLEARED:
        return f"Assignment cleared — {mix or 'release'}"
    if t is EventType.PLAYED:
        return f"Played — {mix or 'release'}"
    if t is EventType.SKIPPED:
        return f"Skipped — {mix or 'release'}"
    if t is EventType.PAST_CLEARED:
        return f"Restored — {mix or 'release'}"
    if t is EventType.PLAYHEAD:
        return f"Playhead — {mix or 'release'}"
    if t is EventType.LAST_HEARD:
        return f"Last heard — {mix or 'release'}"
    if t is EventType.DEVICE_PAIRED:
        return f"Paired — {_device_label(catalog, payload, payload.get('id'))}"
    if t is EventType.DEVICE_UNPAIRED:
        return f"Unpaired — {_device_label(catalog, payload, payload.get('device_id') or payload.get('id'))}"
    if t is EventType.DEVICE_RENAMED:
        label = _device_label(catalog, payload, payload.get("id"))
        name = str(payload.get("name") or "").strip()
        if name:
            return f"Renamed — {label} → {name}"
        return f"Renamed — {label}"
    if t is EventType.RELEASE_CACHED:
        return f"Cached — {mix or 'release'}"
    if t is EventType.RELEASE_UNCACHED:
        return f"Uncached — {mix or 'release'}"
    if t is EventType.FOCUSED_INTENT_SET:
        return f"Focus intent — {_intent_label(catalog, payload.get('intent_id'), payload)}"
    if t is EventType.CURRENT_RELEASE_SET:
        return f"Current — {mix}" if mix else "Current — cleared"
    if t is EventType.LISTENING_MODE_SET:
        return f"Listening — {payload.get('mode') or 'stopped'}"
    return t.value
