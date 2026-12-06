"""SequenceCommitter seam: apply-vs-commit hold discipline and unfilled rebuild."""

from __future__ import annotations

from contextlib import contextmanager
from typing import Any, Iterator
from uuid import uuid4

from tunebag.domain import DeviceHours, Intent
from tunebag.events import EventType
from tunebag.projection import CatalogState
from tunebag.sequence_committer import SequenceCommitter
from tunebag.sequence_provision import EventDraft, SequenceProvisioner


class FakeProvisioner:
    """Controllable stand-in for SequenceProvisioner draft / need decisions."""

    def __init__(self) -> None:
        self.provision_calls: list[object] = []
        self.fillup_calls: list[object] = []
        self.needs_results: dict[object, list[bool]] = {}
        self.rebuild_drafts: dict[object, list[EventDraft]] = {}
        self.fillup_drafts: dict[object, list[EventDraft]] = {}

    def needs_rebuild(
        self,
        intent: Intent,
        catalog: CatalogState,
        *,
        include_underfilled: bool = True,
    ) -> bool:
        queue = self.needs_results.setdefault(intent.id, [])
        if not queue:
            return False
        return queue.pop(0)

    def provision(self, intent: Intent, catalog: CatalogState) -> list[EventDraft]:
        self.provision_calls.append(intent.id)
        return list(
            self.rebuild_drafts.get(
                intent.id,
                [
                    EventDraft(
                        type=EventType.SEQUENCE_BUILT,
                        payload={"intent_id": str(intent.id), "entries": []},
                    )
                ],
            )
        )

    def provision_fillup(
        self,
        intent: Intent,
        catalog: CatalogState,
        *,
        current: Any = None,
    ) -> list[EventDraft]:
        self.fillup_calls.append(intent.id)
        return list(
            self.fillup_drafts.get(
                intent.id,
                [
                    EventDraft(
                        type=EventType.ASSIGNMENT_SET,
                        payload={
                            "intent_id": str(intent.id),
                            "device_id": str(uuid4()),
                            "mix_ids": [],
                            "budget_seconds": 0,
                        },
                    )
                ],
            )
        )


class FakePorts:
    def __init__(self, provisioner: FakeProvisioner | SequenceProvisioner) -> None:
        self.hold_calls = 0
        self.hold_depth = 0
        self.max_hold_depth = 0
        self.appended: list[tuple[EventType, dict[str, Any]]] = []
        self.prune_calls = 0
        self.request_fill_calls = 0
        self._catalog = CatalogState()
        self._intents: list[Intent] = []
        self._provisioner = provisioner

    def add_intent(self, intent: Intent | None = None) -> Intent:
        if intent is None:
            intent = Intent(
                name="Test",
                seed=1,
                device_hours=[
                    DeviceHours(device_id=uuid4(), budget_seconds=3600),
                ],
            )
        self._intents.append(intent)
        self._catalog.upsert_intent(intent)
        return intent

    @contextmanager
    def hold(self) -> Iterator[None]:
        self.hold_calls += 1
        self.hold_depth += 1
        self.max_hold_depth = max(self.max_hold_depth, self.hold_depth)
        try:
            yield
        finally:
            self.hold_depth -= 1

    def append(self, event_type: EventType, payload: dict[str, Any]) -> None:
        self.appended.append((event_type, payload))

    def intents(self) -> list[Intent]:
        return list(self._intents)

    @property
    def catalog(self) -> CatalogState:
        return self._catalog

    @property
    def provisioner(self) -> FakeProvisioner | SequenceProvisioner:
        return self._provisioner

    def prune_unassigned_files(self) -> None:
        self.prune_calls += 1

    def request_fill(self) -> bool:
        self.request_fill_calls += 1
        return True


def test_apply_rebuild_appends_drafts_without_hold() -> None:
    provisioner = FakeProvisioner()
    ports = FakePorts(provisioner)
    intent = ports.add_intent()
    committer = SequenceCommitter(ports)

    committer.apply_rebuild(intent)

    assert ports.hold_calls == 0
    assert provisioner.provision_calls == [intent.id]
    assert ports.appended == [
        (EventType.SEQUENCE_BUILT, {"intent_id": str(intent.id), "entries": []}),
    ]
    assert ports.prune_calls == 0


def test_apply_fillup_appends_drafts_without_hold() -> None:
    provisioner = FakeProvisioner()
    ports = FakePorts(provisioner)
    intent = ports.add_intent()
    committer = SequenceCommitter(ports)

    committer.apply_fillup(intent)

    assert ports.hold_calls == 0
    assert provisioner.fillup_calls == [intent.id]
    assert len(ports.appended) == 1
    assert ports.appended[0][0] is EventType.ASSIGNMENT_SET
    assert ports.prune_calls == 0


def test_commit_rebuild_all_holds_once_applies_all_and_prunes() -> None:
    provisioner = FakeProvisioner()
    ports = FakePorts(provisioner)
    first = ports.add_intent()
    second = ports.add_intent()
    committer = SequenceCommitter(ports)

    committer.commit_rebuild_all()

    assert ports.hold_calls == 1
    assert ports.max_hold_depth == 1
    assert provisioner.provision_calls == [first.id, second.id]
    assert len(ports.appended) == 2
    assert ports.prune_calls == 1
    assert ports.request_fill_calls == 0


def test_commit_fillup_all_holds_once_applies_all_and_prunes() -> None:
    provisioner = FakeProvisioner()
    ports = FakePorts(provisioner)
    first = ports.add_intent()
    second = ports.add_intent()
    committer = SequenceCommitter(ports)

    committer.commit_fillup_all()

    assert ports.hold_calls == 1
    assert ports.max_hold_depth == 1
    assert provisioner.fillup_calls == [first.id, second.id]
    assert len(ports.appended) == 2
    assert ports.prune_calls == 1


def test_commit_rebuild_unfilled_noops_without_hold_when_nothing_needed() -> None:
    provisioner = FakeProvisioner()
    ports = FakePorts(provisioner)
    ports.add_intent()
    committer = SequenceCommitter(ports)

    assert committer.commit_rebuild_unfilled() is False

    assert ports.hold_calls == 0
    assert provisioner.provision_calls == []
    assert ports.appended == []
    assert ports.prune_calls == 0


def test_commit_rebuild_unfilled_rechecks_under_lock_and_skips_peer_filled() -> None:
    provisioner = FakeProvisioner()
    ports = FakePorts(provisioner)
    needed = ports.add_intent()
    peer_filled = ports.add_intent()
    # Pre-hold peek: both need rebuild. Under lock: only ``needed`` still does.
    provisioner.needs_results[needed.id] = [True, True]
    provisioner.needs_results[peer_filled.id] = [True, False]
    committer = SequenceCommitter(ports)

    assert committer.commit_rebuild_unfilled() is True

    assert ports.hold_calls == 1
    assert provisioner.provision_calls == [needed.id]
    assert ports.prune_calls == 1


def test_commit_rebuild_unfilled_no_prune_when_all_rechecks_false() -> None:
    provisioner = FakeProvisioner()
    ports = FakePorts(provisioner)
    intent = ports.add_intent()
    provisioner.needs_results[intent.id] = [True, False]
    committer = SequenceCommitter(ports)

    assert committer.commit_rebuild_unfilled() is False

    assert ports.hold_calls == 1
    assert provisioner.provision_calls == []
    assert ports.prune_calls == 0


def test_apply_rebuild_under_outer_hold_does_not_nest() -> None:
    provisioner = FakeProvisioner()
    ports = FakePorts(provisioner)
    intent = ports.add_intent()
    committer = SequenceCommitter(ports)

    with ports.hold():
        committer.apply_rebuild(intent)

    assert ports.hold_calls == 1
    assert ports.max_hold_depth == 1
    assert provisioner.provision_calls == [intent.id]


def test_apply_fillup_under_outer_hold_does_not_nest() -> None:
    provisioner = FakeProvisioner()
    ports = FakePorts(provisioner)
    intent = ports.add_intent()
    committer = SequenceCommitter(ports)

    with ports.hold():
        committer.apply_fillup(intent)

    assert ports.hold_calls == 1
    assert ports.max_hold_depth == 1
    assert provisioner.fillup_calls == [intent.id]
