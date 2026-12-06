"""SequenceCommitter: journal ceremony for Sequence rebuild / fillup commits.

Owns hold + append of SequenceProvisioner drafts + prune for all-sequence commits.
``apply_*`` assumes the caller already holds the journal; ``commit_*`` opens hold.
Does not own ``defer_auto_sync`` or view-notice batching. SequenceProvisioner stays
draft-only. Drop / Queue end-to-end ownership is a later ticket.
"""

from __future__ import annotations

from collections.abc import Callable, Sequence
from contextlib import AbstractContextManager
from dataclasses import dataclass
from typing import Any, Protocol

from tunebag.domain import Intent
from tunebag.events import EventType
from tunebag.projection import CatalogState
from tunebag.sequence_provision import SequenceProvisioner


class SequenceCommitterPorts(Protocol):
    """Ports DeviceAgent supplies so SequenceCommitter stays free of sync/UI envelope."""

    def hold(self) -> AbstractContextManager[None]: ...

    def append(self, event_type: EventType, payload: dict[str, Any]) -> None: ...

    def intents(self) -> Sequence[Intent]: ...

    @property
    def catalog(self) -> CatalogState: ...

    @property
    def provisioner(self) -> SequenceProvisioner: ...

    def prune_unassigned_files(self) -> None: ...

    def request_fill(self) -> bool: ...


@dataclass(frozen=True)
class BoundSequenceCommitterPorts:
    """Callables bound to a DeviceAgent; satisfies ``SequenceCommitterPorts``."""

    hold: Callable[[], AbstractContextManager[None]]
    append: Callable[[EventType, dict[str, Any]], None]
    intents: Callable[[], Sequence[Intent]]
    _catalog: Callable[[], CatalogState]
    _provisioner: Callable[[], SequenceProvisioner]
    prune_unassigned_files: Callable[[], None]
    request_fill: Callable[[], bool]

    @property
    def catalog(self) -> CatalogState:
        return self._catalog()

    @property
    def provisioner(self) -> SequenceProvisioner:
        return self._provisioner()


class SequenceCommitter:
    """Device-local Sequence rebuild/fillup commit spine."""

    def __init__(self, ports: SequenceCommitterPorts) -> None:
        self._ports = ports

    def apply_rebuild(self, intent: Intent) -> None:
        """Append full-rebuild drafts. Caller already holds the journal."""
        for draft in self._ports.provisioner.provision(intent, self._ports.catalog):
            self._ports.append(draft.type, draft.payload)

    def apply_fillup(self, intent: Intent) -> None:
        """Append fillup drafts. Caller already holds the journal."""
        for draft in self._ports.provisioner.provision_fillup(
            intent, self._ports.catalog
        ):
            self._ports.append(draft.type, draft.payload)

    def commit_rebuild_all(self) -> None:
        """Open hold, rebuild every Intent, prune once."""
        with self._ports.hold():
            for intent in self._ports.intents():
                self.apply_rebuild(intent)
            self._ports.prune_unassigned_files()

    def commit_fillup_all(self) -> None:
        """Open hold, fillup every Intent, prune once."""
        with self._ports.hold():
            for intent in self._ports.intents():
                self.apply_fillup(intent)
            self._ports.prune_unassigned_files()

    def commit_rebuild_unfilled(self, *, include_underfilled: bool = True) -> bool:
        """Rebuild Intents that need it; skip hold when none; re-check under lock.

        Returns True when at least one Intent was rebuilt (and prune ran).
        """
        to_rebuild = [
            intent
            for intent in self._ports.intents()
            if self._ports.provisioner.needs_rebuild(
                intent, self._ports.catalog, include_underfilled=include_underfilled
            )
        ]
        if not to_rebuild:
            return False
        with self._ports.hold():
            rebuilt = False
            for intent in to_rebuild:
                if not self._ports.provisioner.needs_rebuild(
                    intent,
                    self._ports.catalog,
                    include_underfilled=include_underfilled,
                ):
                    continue
                self.apply_rebuild(intent)
                rebuilt = True
            if rebuilt:
                self._ports.prune_unassigned_files()
            return rebuilt
