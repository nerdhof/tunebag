"""SequenceCommitter: journal ceremony for Sequence rebuild / fillup / Drop / Queue.

Owns Drop and Queue end-to-end (validate → trim/`place_in_sequence` → commit spine)
and the Sequence commit spine for rebuild/fillup. ``apply_*`` assumes the caller
already holds the journal; ``commit_*`` / Drop / Queue open hold. Does not own
``defer_auto_sync`` or view-notice batching. SequenceProvisioner stays draft-only.
"""

from __future__ import annotations

from collections.abc import Callable, Sequence
from contextlib import AbstractContextManager
from dataclasses import dataclass
from typing import Any, Protocol
from uuid import UUID

from tunebag.domain import Intent, Sequence as SequenceModel, SequenceEntry
from tunebag.events import EventType
from tunebag.projection import CatalogState
from tunebag.sequence import QueuePosition, matches_filter, place_in_sequence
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

    def live_current_mix_id(self, intent_id: UUID) -> UUID | None: ...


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
    live_current_mix_id: Callable[[UUID], UUID | None]

    @property
    def catalog(self) -> CatalogState:
        return self._catalog()

    @property
    def provisioner(self) -> SequenceProvisioner:
        return self._provisioner()


class SequenceCommitter:
    """Device-local Sequence Drop/Queue + rebuild/fillup commit spine."""

    def __init__(self, ports: SequenceCommitterPorts) -> None:
        self._ports = ports

    def apply_rebuild(self, intent: Intent) -> None:
        """Append full-rebuild drafts. Caller already holds the journal."""
        for draft in self._ports.provisioner.provision(intent, self._ports.catalog):
            self._ports.append(draft.type, draft.payload)

    def apply_fillup(
        self,
        intent: Intent,
        *,
        current: SequenceModel | None = None,
    ) -> None:
        """Append fillup drafts. Caller already holds the journal."""
        for draft in self._ports.provisioner.provision_fillup(
            intent, self._ports.catalog, current=current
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

    def drop_from_sequence(self, intent_id: UUID, mix_id: UUID) -> None:
        """Trim a Release from one Intent's Sequence, then fillup (may re-append).

        Does not mark Played / Skipped / Reject. Refuses the live current Release
        for this Intent (use Skip). See ADR-0010.
        """
        intent = self._ports.catalog.intents.get(intent_id)
        if intent is None:
            raise KeyError(f"unknown intent {intent_id}")
        current = self._ports.catalog.sequences.get(intent_id)
        if current is None:
            raise KeyError(f"sequence not found for intent {intent_id}")
        if mix_id not in {entry.mix_id for entry in current.entries}:
            raise ValueError(f"mix {mix_id} is not in sequence for intent {intent_id}")
        if mix_id == self._ports.live_current_mix_id(intent_id):
            raise ValueError("cannot drop the currently playing Release")
        trimmed = SequenceModel(
            intent_id=intent_id,
            entries=[
                SequenceEntry(
                    mix_id=entry.mix_id,
                    position=entry.position,
                    bucket=entry.bucket,
                )
                for entry in current.entries
                if entry.mix_id != mix_id
            ],
        )
        self._commit_fillup(intent, current=trimmed)

    def queue_on_sequence(
        self,
        intent_id: UUID,
        mix_id: UUID,
        position: QueuePosition,
    ) -> None:
        """Place a Release at the front or back of one Intent's Sequence, then fillup.

        Moves the Release if it is already in the Sequence. Refuses the live
        current Release for this Intent (use Skip). See ADR-0012.
        """
        if position not in ("front", "back"):
            raise ValueError("position must be 'front' or 'back'")
        intent = self._ports.catalog.intents.get(intent_id)
        if intent is None:
            raise KeyError(f"unknown intent {intent_id}")
        mix = self._ports.catalog.mixes.get(mix_id)
        if mix is None:
            raise KeyError(f"unknown mix {mix_id}")
        if mix.rejected:
            raise ValueError("rejected Release cannot be queued")
        if not matches_filter(
            mix, intent.tags, intent.artist_ids, intent.platforms
        ):
            raise ValueError("Release does not match Intent filter")
        current = self._ports.catalog.sequences.get(intent_id)
        if current is None:
            raise KeyError(f"sequence not found for intent {intent_id}")
        live = self._ports.live_current_mix_id(intent_id)
        if mix_id == live:
            raise ValueError("cannot queue the currently playing Release")
        after_mix_id: UUID | None = None
        if position == "front" and live is not None:
            after_mix_id = live
        placed = place_in_sequence(
            current, mix, at=position, after_mix_id=after_mix_id
        )
        self._commit_fillup(intent, current=placed)

    def _commit_fillup(self, intent: Intent, *, current: SequenceModel) -> None:
        """Open hold, append fillup drafts for ``current``, prune, then request_fill."""
        with self._ports.hold():
            self.apply_fillup(intent, current=current)
            self._ports.prune_unassigned_files()
        self._ports.request_fill()
