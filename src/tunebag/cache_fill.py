"""Cache fill: plans and runs filling the Cache for local assignments.

Owns urgency order, actionable gating (peer supply vs Metered / preferred-origin),
the fill pass (coalesce / single-flight / download pool), Fill now / Fill all
overrides, peer fill nudges, and session-local loading / ``failed`` status.
File I/O stays on Release Cache; live Peer handles and origin fetch construction
come from injected ports.
"""

from __future__ import annotations

import logging
import re
import threading
import time
from collections.abc import Callable, Sequence
from concurrent.futures import FIRST_COMPLETED, Future, ThreadPoolExecutor, wait
from contextlib import AbstractContextManager
from dataclasses import dataclass
from typing import Any, Protocol
from uuid import UUID

from tunebag.domain import Assignment, Intent, Mix, Platform
from tunebag.peer_handle import PeerHandle
from tunebag.release_cache import OriginFetch, PeerBytes
from tunebag.ui_notices import UIViewSection

ORIGIN_DOWNLOADS_PER_PLATFORM = 2
# Peer File GET still materialises full Mix/Album bodies in heap (HttpPeerBytes /
# ensure_complete). Cap concurrent peer copies so fill cannot hold tens of GiB.
PEER_COPIES = 2
_ANSI_ESCAPE_RE = re.compile(r"\x1b\[[0-9;]*m")
_CACHE_ERROR_MAX_LEN = 500
_DOWNLOAD_CACHE_NOTICE_SECONDS = 1.0
# Peer copies + origin slots across platforms; keep headroom for peer handoffs.
_FILL_POOL_WORKERS = ORIGIN_DOWNLOADS_PER_PLATFORM * len(Platform) + 8


def clean_cache_error(exc: BaseException) -> str:
    """Strip yt-dlp ANSI and collapse whitespace for UI tooltips."""
    text = _ANSI_ESCAPE_RE.sub("", str(exc)).strip()
    text = " ".join(text.split())
    if len(text) > _CACHE_ERROR_MAX_LEN:
        return text[: _CACHE_ERROR_MAX_LEN - 1] + "…"
    return text


class CacheFillPorts(Protocol):
    """Ports DeviceAgent supplies so Cache fill stays free of Source / meet."""

    def intents(self) -> Sequence[Intent]: ...

    def assignment(
        self, intent_id: UUID, device_id: UUID | None = None
    ) -> Assignment | None: ...

    def mix(self, mix_id: UUID) -> Mix | None: ...

    def has_local_file(self, mix_id: UUID) -> bool: ...

    def files_count(self) -> int: ...

    @property
    def device_id(self) -> UUID: ...

    @property
    def device_priority(self) -> int: ...

    @property
    def metered(self) -> bool: ...

    @property
    def current_mix_id(self) -> UUID | None: ...

    def current_mix_position_seconds(self) -> float: ...

    def live_peer_handles(self) -> Sequence[PeerHandle]: ...

    def origin_fetch_for(
        self,
        mix_id: UUID,
        on_progress: Callable[[int, int | None], None],
    ) -> OriginFetch: ...

    def ensure_complete(
        self,
        mix: Mix,
        *,
        peers: Sequence[PeerBytes],
        origin: OriginFetch | None,
        still_assigned: Callable[[], bool],
        note: Callable[..., None] | None = None,
        wrap_download: Callable[[UUID, Callable[[], None]], None] | None = None,
    ) -> None: ...

    def prune_unassigned_files(self) -> None: ...

    def refresh_intent_folders(self) -> None: ...

    def view_notice_batch(self) -> AbstractContextManager[None]: ...

    def mark_view_sections(self, *sections: UIViewSection) -> None: ...

    def note(self, message: str, *, level: int = logging.INFO) -> None: ...

    @property
    def origin_fetch_enabled(self) -> bool: ...


@dataclass(frozen=True)
class BoundCacheFillPorts:
    """Callables bound to a DeviceAgent; satisfies ``CacheFillPorts``."""

    intents: Callable[[], Sequence[Intent]]
    assignment: Callable[..., Assignment | None]
    mix: Callable[[UUID], Mix | None]
    has_local_file: Callable[[UUID], bool]
    files_count: Callable[[], int]
    _device_id: Callable[[], UUID]
    _device_priority: Callable[[], int]
    _metered: Callable[[], bool]
    _current_mix_id: Callable[[], UUID | None]
    current_mix_position_seconds: Callable[[], float]
    live_peer_handles: Callable[[], Sequence[PeerHandle]]
    origin_fetch_for: Callable[
        [UUID, Callable[[int, int | None], None]], OriginFetch
    ]
    ensure_complete: Callable[..., None]
    prune_unassigned_files: Callable[[], None]
    refresh_intent_folders: Callable[[], None]
    view_notice_batch: Callable[[], AbstractContextManager[None]]
    mark_view_sections: Callable[..., None]
    note: Callable[..., None]
    _origin_fetch_enabled: Callable[[], bool]

    @property
    def device_id(self) -> UUID:
        return self._device_id()

    @property
    def device_priority(self) -> int:
        return self._device_priority()

    @property
    def metered(self) -> bool:
        return self._metered()

    @property
    def current_mix_id(self) -> UUID | None:
        return self._current_mix_id()

    @property
    def origin_fetch_enabled(self) -> bool:
        return self._origin_fetch_enabled()


_FILL_THREAD_NAME = "tunebag-fill"


class CacheFill:
    """Device-local Cache fill policy, sync pass, and background single-flight."""

    def __init__(self, ports: CacheFillPorts) -> None:
        self._ports = ports
        self._lock = threading.Lock()
        self._downloads: dict[UUID, dict[str, Any]] = {}
        self._cache_failures: dict[UUID, str] = {}
        self._download_cache_notice_at: float = 0.0
        self._origin_slots: dict[Platform, threading.Semaphore] = {
            platform: threading.Semaphore(ORIGIN_DOWNLOADS_PER_PLATFORM)
            for platform in Platform
        }
        self._peer_slots = threading.Semaphore(PEER_COPIES)
        # Background fill: single-flight with coalesce of follow-up overrides.
        self._fill_lock = threading.Lock()
        self._fill_in_progress = False
        self._fill_pending = False
        self._fill_pending_override: UUID | None = None
        self._fill_pending_override_all = False
        # Live Peer handles cached for one fill_caches pass (discover once).
        self._pass_live_peers: list[PeerHandle] | None = None

    @property
    def fill_in_progress(self) -> bool:
        with self._fill_lock:
            return self._fill_in_progress

    def request_fill(
        self,
        *,
        override_intent_id: UUID | None = None,
        override_all_intents: bool = False,
    ) -> bool:
        """Start ``fill_caches`` on a daemon thread (single-flight).

        If a fill is already running, coalesce another pass when it finishes
        (preferring Fill all, else a provided fill-now override). Returns True
        if a new thread was started, False if coalesced onto the in-progress fill.
        """
        with self._fill_lock:
            if self._fill_in_progress:
                self._coalesce_fill_override(
                    override_intent_id=override_intent_id,
                    override_all_intents=override_all_intents,
                )
                return False
            self._fill_in_progress = True
            self._fill_pending = False
            self._fill_pending_override = None
            self._fill_pending_override_all = False
            started_override = override_intent_id
            started_override_all = override_all_intents
        thread = threading.Thread(
            target=self._run_fill_background,
            kwargs={
                "override_intent_id": started_override,
                "override_all_intents": started_override_all,
            },
            daemon=True,
            name=_FILL_THREAD_NAME,
        )
        thread.start()
        return True

    def wait_for_fill(self, timeout: float = 30.0) -> None:
        """Block until no background fill is running (for tests)."""
        deadline = time.monotonic() + timeout
        while self.fill_in_progress:
            if time.monotonic() >= deadline:
                raise TimeoutError("fill still in progress")
            time.sleep(0.05)

    def _coalesce_fill_override(
        self,
        *,
        override_intent_id: UUID | None = None,
        override_all_intents: bool = False,
    ) -> None:
        """Record a follow-up fill override while a pass is in progress.

        Fill all supersedes a pending single-intent Fill now; a single override
        is ignored when Fill all is already pending.
        """
        self._fill_pending = True
        if override_all_intents:
            self._fill_pending_override_all = True
            self._fill_pending_override = None
        elif (
            override_intent_id is not None and not self._fill_pending_override_all
        ):
            self._fill_pending_override = override_intent_id

    def _run_fill_background(
        self,
        *,
        override_intent_id: UUID | None = None,
        override_all_intents: bool = False,
    ) -> None:
        try:
            while True:
                try:
                    self.fill_caches(
                        override_intent_id=override_intent_id,
                        override_all_intents=override_all_intents,
                    )
                except Exception as exc:
                    if isinstance(exc, (KeyboardInterrupt, SystemExit)):
                        raise
                    self._ports.note(
                        f"fill caches failed: {exc}", level=logging.WARNING
                    )
                with self._fill_lock:
                    if not self._fill_pending:
                        self._fill_in_progress = False
                        return
                    override_intent_id = self._fill_pending_override
                    override_all_intents = self._fill_pending_override_all
                    self._fill_pending = False
                    self._fill_pending_override = None
                    self._fill_pending_override_all = False
        except BaseException:
            with self._fill_lock:
                self._fill_in_progress = False
                self._fill_pending = False
                self._fill_pending_override = None
                self._fill_pending_override_all = False
            raise

    def _live_peers_for_pass(self) -> Sequence[PeerHandle]:
        if self._pass_live_peers is not None:
            return self._pass_live_peers
        return self._ports.live_peer_handles()

    @property
    def download_lock(self) -> threading.Lock:
        return self._lock

    @property
    def downloads(self) -> dict[UUID, dict[str, Any]]:
        return self._downloads

    @property
    def cache_failures(self) -> dict[UUID, str]:
        return self._cache_failures

    def downloading_mix_id(self) -> UUID | None:
        with self._lock:
            if not self._downloads:
                return None
            return next(iter(self._downloads))

    def download_progress(self) -> dict[str, Any] | None:
        with self._lock:
            if not self._downloads:
                return None
            mix_id, progress = next(iter(self._downloads.items()))
            return {
                "mix_id": mix_id,
                "downloaded_bytes": int(progress["downloaded_bytes"]),
                "total_bytes": progress["total_bytes"],
            }

    def downloads_in_progress(self) -> list[dict[str, Any]]:
        with self._lock:
            return [
                {
                    "mix_id": mix_id,
                    "downloaded_bytes": int(progress["downloaded_bytes"]),
                    "total_bytes": progress["total_bytes"],
                }
                for mix_id, progress in self._downloads.items()
            ]

    def downloads_snapshot(self) -> dict[UUID, dict[str, Any]]:
        with self._lock:
            return {
                mix_id: {
                    "downloaded_bytes": int(progress["downloaded_bytes"]),
                    "total_bytes": progress["total_bytes"],
                }
                for mix_id, progress in self._downloads.items()
            }

    def cache_failure(self, mix_id: UUID) -> str | None:
        return self._cache_failures.get(mix_id)

    def assignment_offset(self, assignment: Assignment, index: int) -> float:
        """Cumulative duration of mixes before ``index`` in the assignment."""
        offset = 0.0
        for mix_id in assignment.mix_ids[:index]:
            mix = self._ports.mix(mix_id)
            if mix is not None:
                offset += float(mix.duration_seconds)
        return offset

    def sequence_progress(self, assignment: Assignment) -> float:
        """Seconds already consumed in this assignment's listen timeline."""
        current = self._ports.current_mix_id
        if current is None or current not in assignment.mix_ids:
            return 0.0
        index = assignment.mix_ids.index(current)
        return self.assignment_offset(
            assignment, index
        ) + self._ports.current_mix_position_seconds()

    def mix_urgency(self, assignment: Assignment, mix_id: UUID) -> float:
        """Time-until-needed: sequence offset minus listen progress (lower first)."""
        if mix_id not in assignment.mix_ids:
            raise ValueError("mix is not in assignment")
        index = assignment.mix_ids.index(mix_id)
        return self.assignment_offset(assignment, index) - self.sequence_progress(
            assignment
        )

    def assignment_min_urgency(self, assignment: Assignment) -> float:
        if not assignment.mix_ids:
            return float("inf")
        return min(self.mix_urgency(assignment, mid) for mid in assignment.mix_ids)

    def fill_caches(
        self,
        *,
        override_intent_id: UUID | None = None,
        override_all_intents: bool = False,
    ) -> int:
        """Fill local assignments from peers or origin (sync pass).

        Missing mixes are fetched in soonest-needed order across intents.
        Origin fetches run up to ``ORIGIN_DOWNLOADS_PER_PLATFORM`` concurrent
        downloads per Platform; peer copies do not consume those slots. Only
        **actionable** gaps are attempted. Returns the number of mixes with
        local audio after the pass.

        If a background ``request_fill`` is already running and this call is not
        on the fill worker thread, coalesce a follow-up pass and wait instead of
        racing a second download pool.
        """
        should_wait = False
        with self._fill_lock:
            if (
                self._fill_in_progress
                and threading.current_thread().name != _FILL_THREAD_NAME
            ):
                self._coalesce_fill_override(
                    override_intent_id=override_intent_id,
                    override_all_intents=override_all_intents,
                )
                should_wait = True
        if should_wait:
            self.wait_for_fill()
            return self._ports.files_count()

        ports = self._ports
        self._pass_live_peers = list(ports.live_peer_handles())
        try:
            return self._fill_caches_pass(
                override_intent_id=override_intent_id,
                override_all_intents=override_all_intents,
            )
        finally:
            self._pass_live_peers = None

    def _fill_caches_pass(
        self,
        *,
        override_intent_id: UUID | None = None,
        override_all_intents: bool = False,
    ) -> int:
        ports = self._ports
        if override_all_intents:
            ports.note("fill caches start (fill-all)")
        elif override_intent_id is not None:
            ports.note(f"fill caches start (fill-now intent={override_intent_id})")
        else:
            ports.note("fill caches start")

        for intent in ports.intents():
            if ports.assignment(intent.id) is None and intent.device_hours:
                other = ", ".join(str(dh.device_id) for dh in intent.device_hours)
                ports.note(
                    f"fill skip: {intent.name} has hours for {other} "
                    f"(not this device {ports.device_id})",
                    level=logging.WARNING,
                )

        attempted: set[tuple[UUID, UUID]] = set()
        # (intent_id, mix_id, origin_platform_or_None, held_peer_slot)
        in_flight: dict[
            Future[None], tuple[UUID, UUID, Platform | None, bool]
        ] = {}

        def _reap_done() -> None:
            done = [fut for fut in in_flight if fut.done()]
            for fut in done:
                intent_id, mix_id, held, held_peer = in_flight.pop(fut)
                if held is not None:
                    self._origin_slots[held].release()
                if held_peer:
                    self._peer_slots.release()
                try:
                    fut.result()
                except Exception as exc:
                    if isinstance(exc, (KeyboardInterrupt, SystemExit)):
                        raise
                    mix = ports.mix(mix_id)
                    label = mix.title if mix is not None else str(mix_id)
                    message = clean_cache_error(exc)
                    self.record_cache_failure(mix_id, message)
                    ports.note(
                        f"download failed: {label}: {message}",
                        level=logging.WARNING,
                    )
                    continue
                if ports.has_local_file(mix_id):
                    self.clear_cache_failure(mix_id)
                    self._nudge_peers_waiting_on_us(intent_id, mix_id)

        with ThreadPoolExecutor(
            max_workers=_FILL_POOL_WORKERS,
            thread_name_prefix="tunebag-dl",
        ) as pool:
            while True:
                _reap_done()
                in_flight_mixes = {
                    mix_id for _, mix_id, _, _ in in_flight.values()
                }
                candidates: list[tuple[float, str, int, UUID, UUID]] = []
                for intent in ports.intents():
                    assignment = ports.assignment(intent.id)
                    if assignment is None:
                        continue
                    for index, mix_id in enumerate(assignment.mix_ids):
                        key = (intent.id, mix_id)
                        if (
                            key in attempted
                            or mix_id in in_flight_mixes
                            or ports.has_local_file(mix_id)
                        ):
                            continue
                        mix = ports.mix(mix_id)
                        if (
                            mix is not None
                            and mix_id != ports.current_mix_id
                            and mix.rejected
                        ):
                            attempted.add(key)
                            continue
                        if not self._fetch_actionable(
                            intent.id,
                            mix_id,
                            override_intent_id=override_intent_id,
                            override_all_intents=override_all_intents,
                        ):
                            continue
                        urgency = self.mix_urgency(assignment, mix_id)
                        candidates.append(
                            (urgency, str(intent.id), index, intent.id, mix_id)
                        )
                candidates.sort()
                started = False
                for _urgency, _intent_key, _index, intent_id, mix_id in candidates:
                    if mix_id in in_flight_mixes:
                        continue
                    held: Platform | None = None
                    held_peer = False
                    if self._peer_can_supply(mix_id):
                        if not self._peer_slots.acquire(blocking=False):
                            continue
                        held_peer = True
                    else:
                        mix = ports.mix(mix_id)
                        if mix is None:
                            attempted.add((intent_id, mix_id))
                            continue
                        if not self._origin_slots[mix.platform].acquire(
                            blocking=False
                        ):
                            continue
                        held = mix.platform
                    attempted.add((intent_id, mix_id))
                    in_flight_mixes.add(mix_id)
                    fut = pool.submit(
                        self._ensure_local_file,
                        intent_id,
                        mix_id,
                        override_intent_id=override_intent_id,
                        override_all_intents=override_all_intents,
                    )
                    in_flight[fut] = (intent_id, mix_id, held, held_peer)
                    started = True
                if not in_flight:
                    break
                if not started:
                    wait(tuple(in_flight.keys()), return_when=FIRST_COMPLETED)

        with ports.view_notice_batch():
            ports.prune_unassigned_files()
            ports.refresh_intent_folders()
        cached = ports.files_count()
        ports.note(f"fill caches end · {cached} cached")
        return cached

    def _peer_can_supply(self, mix_id: UUID) -> bool:
        return any(
            peer.has_release(mix_id) for peer in self._live_peers_for_pass()
        )

    def _fetch_actionable(
        self,
        intent_id: UUID,
        mix_id: UUID,
        *,
        override_intent_id: UUID | None = None,
        override_all_intents: bool = False,
    ) -> bool:
        ports = self._ports
        if ports.has_local_file(mix_id):
            return False
        live = self._live_peers_for_pass()
        if any(peer.has_release(mix_id) for peer in live):
            return True
        preferred_id = self._preferred_origin_device_id(intent_id, mix_id, live)
        if (
            preferred_id is not None
            and preferred_id != ports.device_id
            and not self._origin_override(
                intent_id,
                override_intent_id,
                override_all_intents=override_all_intents,
            )
        ):
            return False
        return self._origin_fetch_allowed(
            intent_id,
            mix_id,
            override_intent_id,
            override_all_intents=override_all_intents,
        )

    def _nudge_peers_waiting_on_us(self, intent_id: UUID, mix_id: UUID) -> None:
        ports = self._ports
        live = self._live_peers_for_pass()
        preferred_id = self._preferred_origin_device_id(intent_id, mix_id, live)
        if preferred_id != ports.device_id:
            return
        for peer in live:
            if self._catalog_assignment_includes(intent_id, mix_id, peer.device_id):
                peer.request_fill()

    def _ensure_local_file(
        self,
        intent_id: UUID,
        mix_id: UUID,
        *,
        override_intent_id: UUID | None = None,
        override_all_intents: bool = False,
    ) -> None:
        ports = self._ports
        if ports.has_local_file(mix_id):
            return
        mix = ports.mix(mix_id)
        if mix is None:
            return
        live = self._live_peers_for_pass()
        peers = [peer.peer_bytes() for peer in live]
        preferred_id = self._preferred_origin_device_id(intent_id, mix_id, live)
        origin: OriginFetch | None = None
        prefer_other = (
            preferred_id is not None and preferred_id != ports.device_id
        )
        if (
            not prefer_other
            or self._origin_override(
                intent_id,
                override_intent_id,
                override_all_intents=override_all_intents,
            )
        ) and self._origin_fetch_allowed(
            intent_id,
            mix_id,
            override_intent_id,
            override_all_intents=override_all_intents,
        ):
            origin = ports.origin_fetch_for(
                mix_id,
                lambda downloaded, total, mid=mix_id: self.on_download_progress(
                    mid, downloaded, total
                ),
            )
        ports.ensure_complete(
            mix,
            peers=peers,
            origin=origin,
            still_assigned=lambda: self._catalog_assignment_includes(
                intent_id, mix_id, ports.device_id
            ),
            note=ports.note,
            wrap_download=self.with_download,
        )

    def on_download_progress(
        self, mix_id: UUID, downloaded: int, total: int | None
    ) -> None:
        with self._lock:
            progress = self._downloads.get(mix_id)
            if progress is None:
                return
            progress["downloaded_bytes"] = max(0, int(downloaded))
            progress["total_bytes"] = None if total is None else max(0, int(total))
        now = time.monotonic()
        if now - self._download_cache_notice_at >= _DOWNLOAD_CACHE_NOTICE_SECONDS:
            self._download_cache_notice_at = now
            self._ports.mark_view_sections(UIViewSection.CACHE)

    def record_cache_failure(self, mix_id: UUID, message: str) -> None:
        with self._lock:
            self._cache_failures[mix_id] = message
        self._ports.mark_view_sections(UIViewSection.CACHE, UIViewSection.PLAYLOG)

    def clear_cache_failure(self, mix_id: UUID) -> None:
        with self._lock:
            removed = self._cache_failures.pop(mix_id, None)
        if removed is not None:
            self._ports.mark_view_sections(UIViewSection.CACHE, UIViewSection.PLAYLOG)

    def with_download(self, mix_id: UUID, action: Callable[[], None]) -> None:
        with self._lock:
            self._downloads[mix_id] = {
                "downloaded_bytes": 0,
                "total_bytes": None,
            }
            self._cache_failures.pop(mix_id, None)
        self._ports.mark_view_sections(UIViewSection.CACHE, UIViewSection.PLAYLOG)
        try:
            action()
        finally:
            with self._lock:
                self._downloads.pop(mix_id, None)
            self._ports.mark_view_sections(UIViewSection.CACHE, UIViewSection.PLAYLOG)

    def _origin_override(
        self,
        intent_id: UUID,
        override_intent_id: UUID | None,
        *,
        override_all_intents: bool,
    ) -> bool:
        """Fill now / Fill all: origin-fetch even when a preferred Peer is live."""
        if override_all_intents:
            return True
        return override_intent_id is not None and intent_id == override_intent_id

    def _origin_fetch_allowed(
        self,
        intent_id: UUID,
        mix_id: UUID,
        override_intent_id: UUID | None,
        *,
        override_all_intents: bool = False,
    ) -> bool:
        if not self._ports.origin_fetch_enabled:
            return False
        if not self._ports.metered:
            return True
        if override_all_intents:
            return True
        if override_intent_id is not None and intent_id == override_intent_id:
            return True
        return mix_id in self._metered_origin_allowlist(intent_id)

    def _metered_origin_allowlist(self, intent_id: UUID) -> set[UUID]:
        assignment = self._ports.assignment(intent_id)
        if assignment is None or not assignment.mix_ids:
            return set()
        mix_ids = assignment.mix_ids
        current = self._ports.current_mix_id
        if current is not None and current in mix_ids:
            index = mix_ids.index(current)
        else:
            index = 0
        allowed = {mix_ids[index]}
        if index + 1 < len(mix_ids):
            allowed.add(mix_ids[index + 1])
        return allowed

    def _preferred_origin_device_id(
        self,
        intent_id: UUID,
        mix_id: UUID,
        live: Sequence[PeerHandle],
    ) -> UUID | None:
        ports = self._ports
        candidates: list[tuple[int, UUID]] = []
        if self._catalog_assignment_includes(intent_id, mix_id, ports.device_id):
            candidates.append((ports.device_priority, ports.device_id))
        for peer in live:
            if self._catalog_assignment_includes(intent_id, mix_id, peer.device_id):
                candidates.append((peer.priority, peer.device_id))
        if not candidates:
            return None
        return min(candidates, key=lambda item: (item[0], str(item[1])))[1]

    def _catalog_assignment_includes(
        self, intent_id: UUID, mix_id: UUID, device_id: UUID
    ) -> bool:
        assignment = self._ports.assignment(intent_id, device_id)
        return assignment is not None and mix_id in assignment.mix_ids
