"""Cache fill owns request_fill single-flight and override coalesce."""

from __future__ import annotations

import threading
from contextlib import nullcontext
from dataclasses import dataclass, field
from typing import Any
from uuid import UUID, uuid4

from tunebag.cache_fill import CacheFill
from tunebag.domain import Assignment, DeviceHours, Intent, Mix, Platform
from tunebag.release_cache import OriginFetch


@dataclass
class _FakeOrigin:
    def fetch_mix(self, mix: Mix) -> bytes:
        return b"audio"

    def fetch_album(self, mix: Mix) -> list[bytes]:
        return [b"track"]


@dataclass
class FakeCacheFillPorts:
    """Minimal ports for Cache fill coalesce / single-flight tests."""

    device_id: UUID
    intent: Intent
    assignment_row: Assignment
    mix_row: Mix
    gate: threading.Event
    entered_ensure: threading.Event
    local_files: set[UUID] = field(default_factory=set)
    ensure_calls: list[UUID] = field(default_factory=list)
    live_peer_calls: int = 0
    notes: list[str] = field(default_factory=list)
    device_priority: int = 1
    metered: bool = False
    current_mix_id: UUID | None = None

    def intents(self):
        return [self.intent]

    def assignment(self, intent_id: UUID, device_id: UUID | None = None):
        target = self.device_id if device_id is None else device_id
        if intent_id == self.assignment_row.intent_id and target == self.device_id:
            return self.assignment_row
        return None

    def mix(self, mix_id: UUID) -> Mix | None:
        return self.mix_row if mix_id == self.mix_row.id else None

    def has_local_file(self, mix_id: UUID) -> bool:
        return mix_id in self.local_files

    def files_count(self) -> int:
        return len(self.local_files)

    def current_mix_position_seconds(self) -> float:
        return 0.0

    def live_peer_handles(self):
        self.live_peer_calls += 1
        return []

    def origin_fetch_for(
        self, mix_id: UUID, on_progress: Any
    ) -> OriginFetch:
        return _FakeOrigin()

    def ensure_complete(
        self,
        mix: Mix,
        *,
        peers,
        origin,
        still_assigned,
        note=None,
        wrap_download=None,
    ) -> None:
        self.ensure_calls.append(mix.id)
        self.entered_ensure.set()

        def _fetch() -> None:
            assert self.gate.wait(timeout=5.0), "ensure gate timed out"
            self.local_files.add(mix.id)

        if wrap_download is not None:
            wrap_download(mix.id, _fetch)
        else:
            _fetch()

    def prune_unassigned_files(self) -> None:
        return None

    def refresh_intent_folders(self) -> None:
        return None

    def view_notice_batch(self):
        return nullcontext()

    def mark_view_sections(self, *sections) -> None:
        return None

    def note(self, message: str, *, level: int = 20) -> None:
        self.notes.append(message)


def _ports_with_one_gap() -> tuple[FakeCacheFillPorts, UUID]:
    device_id = uuid4()
    artist_id = uuid4()
    mix = Mix(
        artist_id=artist_id,
        platform=Platform.SOUNDCLOUD,
        platform_id="a",
        title="Gap",
        url="https://example.com/a",
        duration_seconds=3600,
    )
    intent = Intent(
        name="Fill",
        seed=1,
        device_hours=[DeviceHours(device_id=device_id, budget_seconds=3600)],
    )
    assignment = Assignment(
        intent_id=intent.id,
        device_id=device_id,
        mix_ids=[mix.id],
        budget_seconds=3600,
    )
    gate = threading.Event()
    entered = threading.Event()
    ports = FakeCacheFillPorts(
        device_id=device_id,
        intent=intent,
        assignment_row=assignment,
        mix_row=mix,
        gate=gate,
        entered_ensure=entered,
    )
    return ports, intent.id


def test_request_fill_coalesces_while_in_progress() -> None:
    ports, _intent_id = _ports_with_one_gap()
    fill = CacheFill(ports)

    assert fill.request_fill() is True
    assert ports.entered_ensure.wait(timeout=5.0)
    assert fill.fill_in_progress is True
    assert fill.request_fill() is False
    assert fill.fill_in_progress is True

    ports.gate.set()
    fill.wait_for_fill(timeout=5.0)
    assert fill.fill_in_progress is False
    assert ports.mix_row.id in ports.local_files
    assert len(ports.ensure_calls) == 1


def test_request_fill_fill_all_supersedes_pending_fill_now() -> None:
    ports, intent_id = _ports_with_one_gap()
    fill = CacheFill(ports)

    assert fill.request_fill() is True
    assert ports.entered_ensure.wait(timeout=5.0)
    assert fill.request_fill(override_intent_id=intent_id) is False
    assert fill.request_fill(override_all_intents=True) is False

    ports.gate.set()
    fill.wait_for_fill(timeout=5.0)
    assert fill.fill_in_progress is False
    # First pass fills the gap; coalesced follow-up runs as Fill all (not fill-now).
    assert ports.mix_row.id in ports.local_files
    assert any("fill-all" in note for note in ports.notes)
    assert not any("fill-now" in note for note in ports.notes)
