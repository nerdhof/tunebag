"""SequenceCommitter seam: apply-vs-commit, unfilled rebuild, Drop/Queue."""

from __future__ import annotations

from contextlib import contextmanager
from typing import Any, Iterator
from uuid import UUID, uuid4

import pytest

from tunebag.domain import (
    DeviceHours,
    Intent,
    Mix,
    Platform,
    Sequence,
    SequenceEntry,
    StarBucket,
    Stars,
)
from tunebag.events import EventType
from tunebag.projection import CatalogState
from tunebag.sequence_committer import SequenceCommitter
from tunebag.sequence_provision import EventDraft, SequenceProvisioner


class FakeProvisioner:
    """Controllable stand-in for SequenceProvisioner draft / need decisions."""

    def __init__(self) -> None:
        self.provision_calls: list[object] = []
        self.fillup_calls: list[tuple[object, Any]] = []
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
        self.fillup_calls.append((intent.id, current))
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
        self.ceremony: list[str] = []
        self.live_current: dict[UUID, UUID | None] = {}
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

    def add_mix(
        self,
        *,
        tags: list[str] | None = None,
        rejected: bool = False,
        title: str = "Mix",
    ) -> Mix:
        mix = Mix(
            artist_id=uuid4(),
            platform=Platform.SOUNDCLOUD,
            platform_id=title.lower().replace(" ", "-") + str(uuid4())[:8],
            title=title,
            url=f"https://example.com/{uuid4()}",
            duration_seconds=3600,
            tags=tags if tags is not None else ["set"],
            stars=Stars.FIVE,
            rejected=rejected,
        )
        self._catalog.add_mix(mix)
        return mix

    def set_sequence(self, intent_id: UUID, mix_ids: list[UUID]) -> Sequence:
        sequence = Sequence(
            intent_id=intent_id,
            entries=[
                SequenceEntry(
                    mix_id=mix_id,
                    position=index,
                    bucket=StarBucket.FIVE,
                )
                for index, mix_id in enumerate(mix_ids)
            ],
        )
        self._catalog.set_sequence(sequence)
        return sequence

    def live_current_mix_id(self, intent_id: UUID) -> UUID | None:
        return self.live_current.get(intent_id)

    @contextmanager
    def hold(self) -> Iterator[None]:
        self.hold_calls += 1
        self.hold_depth += 1
        self.max_hold_depth = max(self.max_hold_depth, self.hold_depth)
        self.ceremony.append("hold_enter")
        try:
            yield
        finally:
            self.hold_depth -= 1
            self.ceremony.append("hold_exit")

    def append(self, event_type: EventType, payload: dict[str, Any]) -> None:
        self.appended.append((event_type, payload))
        self.ceremony.append("append")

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
        self.ceremony.append("prune")

    def request_fill(self) -> bool:
        self.request_fill_calls += 1
        self.ceremony.append("request_fill")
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
    assert [intent_id for intent_id, _ in provisioner.fillup_calls] == [intent.id]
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
    assert [intent_id for intent_id, _ in provisioner.fillup_calls] == [
        first.id,
        second.id,
    ]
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
    assert [intent_id for intent_id, _ in provisioner.fillup_calls] == [intent.id]


def test_drop_refuses_unknown_intent() -> None:
    ports = FakePorts(FakeProvisioner())
    committer = SequenceCommitter(ports)

    with pytest.raises(KeyError, match="unknown intent"):
        committer.drop_from_sequence(uuid4(), uuid4())

    assert ports.hold_calls == 0
    assert ports.request_fill_calls == 0


def test_drop_refuses_missing_sequence() -> None:
    ports = FakePorts(FakeProvisioner())
    intent = ports.add_intent()
    committer = SequenceCommitter(ports)

    with pytest.raises(KeyError, match="sequence not found"):
        committer.drop_from_sequence(intent.id, uuid4())

    assert ports.hold_calls == 0
    assert ports.request_fill_calls == 0


def test_drop_refuses_mix_not_in_sequence() -> None:
    ports = FakePorts(FakeProvisioner())
    intent = ports.add_intent()
    a = ports.add_mix(title="A")
    ports.set_sequence(intent.id, [a.id])
    committer = SequenceCommitter(ports)

    with pytest.raises(ValueError, match="is not in sequence"):
        committer.drop_from_sequence(intent.id, uuid4())

    assert ports.hold_calls == 0
    assert ports.request_fill_calls == 0


def test_drop_refuses_live_current() -> None:
    ports = FakePorts(FakeProvisioner())
    intent = ports.add_intent()
    a = ports.add_mix(title="A")
    b = ports.add_mix(title="B")
    ports.set_sequence(intent.id, [a.id, b.id])
    ports.live_current[intent.id] = a.id
    committer = SequenceCommitter(ports)

    with pytest.raises(ValueError, match="currently playing"):
        committer.drop_from_sequence(intent.id, a.id)

    assert ports.hold_calls == 0
    assert ports.request_fill_calls == 0


def test_drop_trims_and_commits_fillup_with_prune_then_request_fill() -> None:
    provisioner = FakeProvisioner()
    ports = FakePorts(provisioner)
    intent = ports.add_intent()
    a = ports.add_mix(title="A")
    b = ports.add_mix(title="B")
    c = ports.add_mix(title="C")
    ports.set_sequence(intent.id, [a.id, b.id, c.id])
    committer = SequenceCommitter(ports)

    committer.drop_from_sequence(intent.id, b.id)

    assert ports.hold_calls == 1
    assert ports.max_hold_depth == 1
    assert len(provisioner.fillup_calls) == 1
    fillup_intent_id, current = provisioner.fillup_calls[0]
    assert fillup_intent_id == intent.id
    assert current is not None
    assert [entry.mix_id for entry in current.entries] == [a.id, c.id]
    assert ports.prune_calls == 1
    assert ports.request_fill_calls == 1
    assert ports.ceremony == [
        "hold_enter",
        "append",
        "prune",
        "hold_exit",
        "request_fill",
    ]


def test_queue_refuses_bad_position() -> None:
    ports = FakePorts(FakeProvisioner())
    intent = ports.add_intent()
    mix = ports.add_mix()
    ports.set_sequence(intent.id, [mix.id])
    committer = SequenceCommitter(ports)

    with pytest.raises(ValueError, match="position must be"):
        committer.queue_on_sequence(intent.id, mix.id, "middle")  # type: ignore[arg-type]

    assert ports.hold_calls == 0
    assert ports.request_fill_calls == 0


def test_queue_refuses_unknown_intent() -> None:
    ports = FakePorts(FakeProvisioner())
    committer = SequenceCommitter(ports)

    with pytest.raises(KeyError, match="unknown intent"):
        committer.queue_on_sequence(uuid4(), uuid4(), "front")


def test_queue_refuses_unknown_mix() -> None:
    ports = FakePorts(FakeProvisioner())
    intent = ports.add_intent()
    committer = SequenceCommitter(ports)

    with pytest.raises(KeyError, match="unknown mix"):
        committer.queue_on_sequence(intent.id, uuid4(), "front")


def test_queue_refuses_rejected() -> None:
    ports = FakePorts(FakeProvisioner())
    intent = ports.add_intent()
    mix = ports.add_mix(rejected=True)
    ports.set_sequence(intent.id, [])
    committer = SequenceCommitter(ports)

    with pytest.raises(ValueError, match="rejected"):
        committer.queue_on_sequence(intent.id, mix.id, "back")

    assert ports.hold_calls == 0
    assert ports.request_fill_calls == 0


def test_queue_refuses_non_matching() -> None:
    ports = FakePorts(FakeProvisioner())
    intent = ports.add_intent(
        Intent(
            name="Tagged",
            seed=1,
            tags=["house"],
            device_hours=[DeviceHours(device_id=uuid4(), budget_seconds=3600)],
        )
    )
    mix = ports.add_mix(tags=["techno"], title="Techno")
    ports.set_sequence(intent.id, [])
    committer = SequenceCommitter(ports)

    with pytest.raises(ValueError, match="does not match"):
        committer.queue_on_sequence(intent.id, mix.id, "back")


def test_queue_refuses_missing_sequence() -> None:
    ports = FakePorts(FakeProvisioner())
    intent = ports.add_intent()
    mix = ports.add_mix()
    committer = SequenceCommitter(ports)

    with pytest.raises(KeyError, match="sequence not found"):
        committer.queue_on_sequence(intent.id, mix.id, "back")


def test_queue_refuses_live_current() -> None:
    ports = FakePorts(FakeProvisioner())
    intent = ports.add_intent()
    a = ports.add_mix(title="A")
    b = ports.add_mix(title="B")
    ports.set_sequence(intent.id, [a.id, b.id])
    ports.live_current[intent.id] = a.id
    committer = SequenceCommitter(ports)

    with pytest.raises(ValueError, match="currently playing"):
        committer.queue_on_sequence(intent.id, a.id, "back")


def test_queue_front_while_live_inserts_after_current() -> None:
    provisioner = FakeProvisioner()
    ports = FakePorts(provisioner)
    intent = ports.add_intent()
    a = ports.add_mix(title="A")
    b = ports.add_mix(title="B")
    c = ports.add_mix(title="C")
    ports.set_sequence(intent.id, [a.id, b.id])
    ports.live_current[intent.id] = a.id
    committer = SequenceCommitter(ports)

    committer.queue_on_sequence(intent.id, c.id, "front")

    _, current = provisioner.fillup_calls[0]
    assert [entry.mix_id for entry in current.entries] == [a.id, c.id, b.id]
    assert ports.ceremony == [
        "hold_enter",
        "append",
        "prune",
        "hold_exit",
        "request_fill",
    ]


def test_queue_front_when_not_live_is_absolute_front() -> None:
    provisioner = FakeProvisioner()
    ports = FakePorts(provisioner)
    intent = ports.add_intent()
    a = ports.add_mix(title="A")
    b = ports.add_mix(title="B")
    c = ports.add_mix(title="C")
    ports.set_sequence(intent.id, [a.id, b.id])
    committer = SequenceCommitter(ports)

    committer.queue_on_sequence(intent.id, c.id, "front")

    _, current = provisioner.fillup_calls[0]
    assert [entry.mix_id for entry in current.entries] == [c.id, a.id, b.id]


def test_queue_back_appends() -> None:
    provisioner = FakeProvisioner()
    ports = FakePorts(provisioner)
    intent = ports.add_intent()
    a = ports.add_mix(title="A")
    b = ports.add_mix(title="B")
    c = ports.add_mix(title="C")
    ports.set_sequence(intent.id, [a.id, b.id])
    committer = SequenceCommitter(ports)

    committer.queue_on_sequence(intent.id, c.id, "back")

    _, current = provisioner.fillup_calls[0]
    assert [entry.mix_id for entry in current.entries] == [a.id, b.id, c.id]


def test_queue_moves_when_already_present() -> None:
    provisioner = FakeProvisioner()
    ports = FakePorts(provisioner)
    intent = ports.add_intent()
    a = ports.add_mix(title="A")
    b = ports.add_mix(title="B")
    c = ports.add_mix(title="C")
    ports.set_sequence(intent.id, [a.id, b.id, c.id])
    committer = SequenceCommitter(ports)

    committer.queue_on_sequence(intent.id, c.id, "front")

    _, current = provisioner.fillup_calls[0]
    ids = [entry.mix_id for entry in current.entries]
    assert ids.count(c.id) == 1
    assert ids == [c.id, a.id, b.id]
