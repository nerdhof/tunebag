"""Device-local UI view notices (not the signed catalog EventLog).

Typed section signals so open browsers can refetch affected surfaces. Notices
stay on this Device; they are not replicated between Peers.
"""

from __future__ import annotations

import threading
from collections import deque
from collections.abc import Callable
from dataclasses import dataclass
from enum import StrEnum


class UIViewSection(StrEnum):
    MIXES = "mixes"
    PLAYLOG = "playlog"
    INTENTS = "intents"
    PEERS = "peers"
    CACHE = "cache"
    ACTIVITY = "activity"
    PAIRING_SESSION = "pairing_session"
    PLAYER = "player"


@dataclass(frozen=True)
class UIViewNotice:
    section: UIViewSection


_SECTION_ORDER = (
    UIViewSection.MIXES,
    UIViewSection.PLAYLOG,
    UIViewSection.INTENTS,
    UIViewSection.PEERS,
    UIViewSection.CACHE,
    UIViewSection.ACTIVITY,
    UIViewSection.PAIRING_SESSION,
    UIViewSection.PLAYER,
)


# Undrained history cap: only tests call ``drain()``; live subscribers (SSE,
# Shell bridge) must not make a long-running host grow without bound.
_DRAINED_MAX = 1024


class ViewNoticeBus:
    """Thread-safe coalesce of UI section notices for subscribers and drain.

    Batch depth and pending sections are **thread-local**. A background
    auto-sync rebuild must not nest under a live ``rate_mix`` / ``reject_mix``
    batch on another thread — shared depth left notices pending forever and
    froze the companion after annotate submit.
    """

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._local = threading.local()
        self._drained: deque[UIViewNotice] = deque(maxlen=_DRAINED_MAX)
        self._subscribers: list[Callable[[UIViewNotice], None]] = []

    def _thread_state(self) -> tuple[int, set[UIViewSection]]:
        depth = getattr(self._local, "depth", 0)
        pending = getattr(self._local, "pending", None)
        if pending is None:
            pending = set()
            self._local.pending = pending
            self._local.depth = depth
        return depth, pending

    @property
    def batch_depth(self) -> int:
        """This thread's coalesce depth."""
        return getattr(self._local, "depth", 0)

    def begin_batch(self) -> None:
        depth, _pending = self._thread_state()
        self._local.depth = depth + 1

    def end_batch(self) -> None:
        depth, pending = self._thread_state()
        if depth <= 0:
            raise RuntimeError("view notice batch ended without begin")
        self._local.depth = depth - 1
        callbacks: list[tuple[Callable[[UIViewNotice], None], UIViewNotice]] = []
        if self._local.depth == 0:
            callbacks = self._flush(pending)
            self._local.pending = set()
        for callback, notice in callbacks:
            callback(notice)

    def mark(self, *sections: UIViewSection) -> None:
        depth, pending = self._thread_state()
        pending.update(sections)
        callbacks: list[tuple[Callable[[UIViewNotice], None], UIViewNotice]] = []
        if depth == 0:
            callbacks = self._flush(pending)
            self._local.pending = set()
        for callback, notice in callbacks:
            callback(notice)

    def drain(self) -> list[UIViewNotice]:
        with self._lock:
            notices = list(self._drained)
            self._drained.clear()
            return notices

    def subscribe(
        self, callback: Callable[[UIViewNotice], None]
    ) -> Callable[[], None]:
        with self._lock:
            self._subscribers.append(callback)

        def unsubscribe() -> None:
            with self._lock:
                try:
                    self._subscribers.remove(callback)
                except ValueError:
                    pass

        return unsubscribe

    def _flush(
        self, sections: set[UIViewSection]
    ) -> list[tuple[Callable[[UIViewNotice], None], UIViewNotice]]:
        if not sections:
            return []
        notices = [
            UIViewNotice(section=section)
            for section in _SECTION_ORDER
            if section in sections
        ]
        with self._lock:
            self._drained.extend(notices)
            subscribers = list(self._subscribers)
        callbacks: list[tuple[Callable[[UIViewNotice], None], UIViewNotice]] = []
        for notice in notices:
            for callback in subscribers:
                callbacks.append((callback, notice))
        return callbacks
