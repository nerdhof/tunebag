"""Mesh listening Events (ADR-0017): Python section notices + Activity summary."""

from __future__ import annotations

from datetime import datetime
from uuid import uuid4

import pytest

from tunebag.agent import _VIEW_SECTIONS_FOR_EVENT
from tunebag.event_summary import summarize_event
from tunebag.events import Event, EventType
from tunebag.projection import PROJECTION_VERSION, CatalogState
from tunebag.ui_notices import UIViewSection

MESH_LISTENING = (
    EventType.FOCUSED_INTENT_SET,
    EventType.CURRENT_RELEASE_SET,
    EventType.LISTENING_MODE_SET,
)


def test_projection_version_is_four_in_lockstep_with_rust() -> None:
    assert PROJECTION_VERSION == 4


@pytest.mark.parametrize("event_type", MESH_LISTENING)
def test_mesh_listening_events_notify_playlog_player_and_activity(
    event_type: EventType,
) -> None:
    assert set(_VIEW_SECTIONS_FOR_EVENT[event_type]) == {
        UIViewSection.PLAYLOG,
        UIViewSection.PLAYER,
        UIViewSection.ACTIVITY,
    }


def _event(event_type: EventType, payload: dict) -> Event:
    return Event(
        type=event_type,
        device_id=uuid4(),
        created_at=datetime(2024, 1, 1, 12, 0, 0),
        seq=1,
        payload=payload,
    )


def test_mesh_listening_events_have_activity_summaries() -> None:
    catalog = CatalogState()
    focus = summarize_event(
        _event(EventType.FOCUSED_INTENT_SET, {"intent_id": str(uuid4())}), catalog
    )
    assert focus.startswith("Focus")
    cleared = summarize_event(_event(EventType.CURRENT_RELEASE_SET, {"mix_id": None}), catalog)
    assert cleared.startswith("Current")
    mode = summarize_event(_event(EventType.LISTENING_MODE_SET, {"mode": "paused"}), catalog)
    assert "paused" in mode


def test_past_cleared_notifies_playlog_and_summarises() -> None:
    assert UIViewSection.PLAYLOG in set(_VIEW_SECTIONS_FOR_EVENT[EventType.PAST_CLEARED])
    summary = summarize_event(
        _event(EventType.PAST_CLEARED, {"mix_id": str(uuid4())}), CatalogState()
    )
    assert summary.startswith("Restored")
