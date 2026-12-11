"""Shared Cache fill test doubles (fake ports + PeerHandle)."""

from __future__ import annotations

import threading
from collections.abc import Callable, Sequence
from contextlib import nullcontext
from dataclasses import dataclass, field
from types import SimpleNamespace
from typing import Any
from uuid import UUID, uuid4

from tunebag.domain import Assignment, DeviceHours, Intent, Mix, Platform
from tunebag.peer_handle import HttpPeerHandle
from tunebag.release_cache import OriginFetch, PeerBytes
from tunebag.ui_notices import UIViewSection


@dataclass
class FakeOrigin:
    """Origin fetch that records mix ids and optionally fails."""

    ports: FakeCacheFillPorts
    on_progress: Callable[[int, int | None], None] | None = None

    def fetch_mix(self, mix: Mix) -> bytes:
        self.ports.origin_calls.append(mix.id)
        if mix.id in self.ports.origin_failures:
            raise ValueError(self.ports.origin_failures[mix.id])
        data = self.ports.origin_bytes.get(mix.id, b"audio")
        if self.on_progress is not None:
            self.on_progress(len(data), len(data))
        return data

    def fetch_album(self, mix: Mix) -> list[bytes]:
        return [self.fetch_mix(mix)]


@dataclass
class FakePeerBytes:
    name: str
    files: dict[UUID, bytes]

    def file_bytes(self, mix_id: UUID) -> bytes | None:
        return self.files.get(mix_id)

    def album_track_bytes(self, mix_id: UUID) -> list[bytes] | None:
        data = self.files.get(mix_id)
        return None if data is None else [data]


@dataclass
class FakePeerHandle:
    """In-memory PeerHandle for Cache fill policy tests."""

    device_id: UUID
    priority: int
    name: str
    files: dict[UUID, bytes]
    on_request_fill: Callable[[], None] | None = None
    request_fill_calls: list[str] = field(default_factory=list)

    @property
    def live(self) -> bool:
        return True

    def has_release(self, mix_id: UUID) -> bool:
        return mix_id in self.files

    def peer_bytes(self) -> PeerBytes:
        return FakePeerBytes(name=self.name, files=self.files)

    def has_cover(self, mix_id: UUID) -> bool:
        return False

    def cover_bytes(self, mix_id: UUID) -> bytes | None:
        return None

    def request_fill(self) -> None:
        self.request_fill_calls.append(self.name)
        if self.on_request_fill is not None:
            self.on_request_fill()


@dataclass
class FakeHttpPeerClient:
    """In-memory HTTP client for HttpPeerHandle / HttpPeerBytes."""

    files: dict[UUID, bytes]

    def head(self, url: str, **kwargs: Any) -> Any:
        mix_id = _mix_id_from_files_url(url)
        if mix_id is None or mix_id not in self.files:
            return SimpleNamespace(status_code=404, headers={}, content=b"")
        return SimpleNamespace(status_code=200, headers={}, content=b"")

    def get(self, url: str, **kwargs: Any) -> Any:
        mix_id = _mix_id_from_files_url(url)
        if mix_id is None or mix_id not in self.files:
            return SimpleNamespace(status_code=404, headers={}, content=b"")
        return SimpleNamespace(
            status_code=200, headers={}, content=self.files[mix_id]
        )

    def close(self) -> None:
        return None


def _mix_id_from_files_url(url: str) -> UUID | None:
    # /api/files/{mix_id} or /api/files/{mix_id}/tracks/N
    parts = url.strip("/").split("/")
    try:
        idx = parts.index("files")
    except ValueError:
        return None
    if idx + 1 >= len(parts):
        return None
    try:
        return UUID(parts[idx + 1])
    except ValueError:
        return None


def http_peer_handle(
    *,
    device_id: UUID,
    priority: int,
    name: str,
    files: dict[UUID, bytes],
    on_request_fill: Callable[[], None],
) -> HttpPeerHandle:
    return HttpPeerHandle(
        device_id=device_id,
        priority=priority,
        name=name,
        client_factory=lambda: FakeHttpPeerClient(files),
        request_fill=on_request_fill,
    )


@dataclass
class FakeCacheFillPorts:
    """Configurable CacheFillPorts for policy + coalesce tests."""

    device_id: UUID
    device_priority: int = 1
    metered: bool = False
    origin_fetch_enabled_flag: bool = True
    current_mix_id: UUID | None = None
    current_position_seconds: float = 0.0
    intent_rows: list[Intent] = field(default_factory=list)
    mixes: dict[UUID, Mix] = field(default_factory=dict)
    # (intent_id, device_id) -> Assignment
    assignments: dict[tuple[UUID, UUID], Assignment] = field(default_factory=dict)
    local_files: dict[UUID, bytes] = field(default_factory=dict)
    origin_bytes: dict[UUID, bytes] = field(default_factory=dict)
    origin_failures: dict[UUID, str] = field(default_factory=dict)
    live_peers: list[Any] = field(default_factory=list)
    origin_calls: list[UUID] = field(default_factory=list)
    ensure_calls: list[UUID] = field(default_factory=list)
    ensure_origins: list[bool] = field(default_factory=list)
    prune_calls: int = 0
    refresh_folder_calls: int = 0
    marked_sections: list[tuple[UIViewSection, ...]] = field(default_factory=list)
    notes: list[str] = field(default_factory=list)
    live_peer_calls: int = 0
    # Optional gate for coalesce / concurrency tests.
    gate: threading.Event | None = None
    entered_ensure: threading.Event | None = None
    # Per-call concurrency tracking (platform name -> active count).
    active_by_platform: dict[str, int] = field(default_factory=dict)
    peak_by_platform: dict[str, int] = field(default_factory=dict)
    active_peer_copies: int = 0
    peak_peer_copies: int = 0
    ensure_started: list[UUID] = field(default_factory=list)
    _lock: threading.Lock = field(default_factory=threading.Lock)

    def intents(self) -> Sequence[Intent]:
        return list(self.intent_rows)

    def assignment(
        self, intent_id: UUID, device_id: UUID | None = None
    ) -> Assignment | None:
        target = self.device_id if device_id is None else device_id
        return self.assignments.get((intent_id, target))

    def mix(self, mix_id: UUID) -> Mix | None:
        return self.mixes.get(mix_id)

    def has_local_file(self, mix_id: UUID) -> bool:
        return mix_id in self.local_files

    def files_count(self) -> int:
        return len(self.local_files)

    def current_mix_position_seconds(self) -> float:
        return self.current_position_seconds

    def live_peer_handles(self) -> Sequence[Any]:
        self.live_peer_calls += 1
        return list(self.live_peers)

    @property
    def origin_fetch_enabled(self) -> bool:
        return self.origin_fetch_enabled_flag

    def origin_fetch_for(
        self, mix_id: UUID, on_progress: Callable[[int, int | None], None]
    ) -> OriginFetch:
        return FakeOrigin(ports=self, on_progress=on_progress)

    def peer_handle_for(
        self,
        other: FakeCacheFillPorts,
        *,
        name: str,
        on_request_fill: Callable[[], None] | None = None,
    ) -> FakePeerHandle:
        return FakePeerHandle(
            device_id=other.device_id,
            priority=other.device_priority,
            name=name,
            files=other.local_files,
            on_request_fill=on_request_fill,
        )

    def mirror_catalog_from(self, other: FakeCacheFillPorts) -> None:
        self.mixes.update(other.mixes)
        self.origin_bytes.update(other.origin_bytes)
        self.intent_rows = list(other.intent_rows)
        self.assignments.update(other.assignments)

    def ensure_complete(
        self,
        mix: Mix,
        *,
        peers: Sequence[PeerBytes],
        origin: OriginFetch | None,
        still_assigned: Callable[[], bool],
        note: Callable[..., None] | None = None,
        wrap_download: Callable[[UUID, Callable[[], None]], None] | None = None,
    ) -> None:
        with self._lock:
            self.ensure_calls.append(mix.id)
            self.ensure_origins.append(origin is not None)
            self.ensure_started.append(mix.id)
        if self.entered_ensure is not None:
            self.entered_ensure.set()
        if not still_assigned():
            return

        def _fetch() -> None:
            platform = mix.platform.value
            # Peer-supply jobs are submitted only when a live peer has the Release;
            # count them before the gate so peak matches CacheFill's peer slots.
            peer_job = any(peer.file_bytes(mix.id) is not None for peer in peers)
            with self._lock:
                self.active_by_platform[platform] = (
                    self.active_by_platform.get(platform, 0) + 1
                )
                self.peak_by_platform[platform] = max(
                    self.peak_by_platform.get(platform, 0),
                    self.active_by_platform[platform],
                )
                if peer_job:
                    self.active_peer_copies += 1
                    self.peak_peer_copies = max(
                        self.peak_peer_copies, self.active_peer_copies
                    )
            try:
                if self.gate is not None:
                    assert self.gate.wait(timeout=5.0), "ensure gate timed out"
                if not still_assigned():
                    return
                for peer in peers:
                    data = peer.file_bytes(mix.id)
                    if data is not None:
                        if still_assigned():
                            self.local_files[mix.id] = data
                        return
                if origin is None:
                    return
                data = origin.fetch_mix(mix)
                if still_assigned():
                    self.local_files[mix.id] = data
            finally:
                with self._lock:
                    self.active_by_platform[platform] = (
                        self.active_by_platform.get(platform, 0) - 1
                    )
                    if peer_job:
                        self.active_peer_copies -= 1

        if wrap_download is not None:
            wrap_download(mix.id, _fetch)
        else:
            _fetch()

    def prune_unassigned_files(self) -> None:
        self.prune_calls += 1
        assigned: set[UUID] = set()
        for assignment in self.assignments.values():
            if assignment.device_id == self.device_id:
                assigned.update(assignment.mix_ids)
        for mix_id in list(self.local_files):
            if mix_id not in assigned:
                del self.local_files[mix_id]

    def refresh_intent_folders(self) -> None:
        self.refresh_folder_calls += 1

    def view_notice_batch(self):
        return nullcontext()

    def mark_view_sections(self, *sections: UIViewSection) -> None:
        self.marked_sections.append(tuple(sections))

    def note(self, message: str, *, level: int = 20) -> None:
        self.notes.append(message)

    def add_mix(
        self,
        *,
        title: str,
        duration_seconds: int = 3600,
        platform: Platform = Platform.SOUNDCLOUD,
        platform_id: str | None = None,
        played: bool = False,
        rejected: bool = False,
        url: str | None = None,
    ) -> Mix:
        pid = platform_id or title.lower().replace(" ", "-")
        mix = Mix(
            artist_id=uuid4(),
            platform=platform,
            platform_id=pid,
            title=title,
            url=url or f"https://example.com/{pid}",
            duration_seconds=duration_seconds,
            played=played,
            rejected=rejected,
        )
        self.mixes[mix.id] = mix
        self.origin_bytes.setdefault(mix.id, f"audio:{pid}".encode())
        return mix

    def add_intent(
        self,
        *,
        name: str,
        mix_ids: Sequence[UUID],
        budget_seconds: int | None = None,
        device_id: UUID | None = None,
        seed: int = 1,
    ) -> Intent:
        target = self.device_id if device_id is None else device_id
        budget = budget_seconds
        if budget is None:
            budget = sum(
                int(self.mixes[mid].duration_seconds)
                for mid in mix_ids
                if mid in self.mixes
            ) or 3600
        intent = Intent(
            name=name,
            seed=seed,
            device_hours=[DeviceHours(device_id=target, budget_seconds=budget)],
        )
        self.intent_rows.append(intent)
        self.set_assignment(intent.id, target, list(mix_ids), budget)
        return intent

    def set_assignment(
        self,
        intent_id: UUID,
        device_id: UUID,
        mix_ids: Sequence[UUID],
        budget_seconds: int,
    ) -> Assignment:
        assignment = Assignment(
            intent_id=intent_id,
            device_id=device_id,
            mix_ids=list(mix_ids),
            budget_seconds=budget_seconds,
        )
        self.assignments[(intent_id, device_id)] = assignment
        # Keep intent.device_hours aware of other devices when shared.
        for intent in self.intent_rows:
            if intent.id != intent_id:
                continue
            existing = {dh.device_id for dh in intent.device_hours}
            if device_id not in existing:
                intent.device_hours.append(
                    DeviceHours(device_id=device_id, budget_seconds=budget_seconds)
                )
        return assignment


def ports_with_one_gap() -> tuple[FakeCacheFillPorts, UUID]:
    """One missing mix; optional gate for coalesce tests."""
    device_id = uuid4()
    ports = FakeCacheFillPorts(device_id=device_id)
    mix = ports.add_mix(title="Gap", platform_id="a")
    intent = ports.add_intent(name="Fill", mix_ids=[mix.id], budget_seconds=3600)
    ports.gate = threading.Event()
    ports.entered_ensure = threading.Event()
    return ports, intent.id
