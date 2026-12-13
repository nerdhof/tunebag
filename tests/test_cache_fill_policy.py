"""Cache fill policy: urgency, peer vs origin, Metered, failures — fake ports."""

from __future__ import annotations

import threading
from uuid import uuid4

from cache_fill_fakes import FakeCacheFillPorts, FakePeerHandle

from tunebag.cache_fill import (
    ORIGIN_DOWNLOADS_PER_PLATFORM,
    PEER_COPIES,
    CacheFill,
)
from tunebag.domain import Platform
from tunebag.ui_notices import UIViewSection


def _device_ports(*, priority: int = 1) -> FakeCacheFillPorts:
    return FakeCacheFillPorts(device_id=uuid4(), device_priority=priority)


def test_origin_fills_assignment_when_no_peers() -> None:
    ports = _device_ports()
    mix = ports.add_mix(title="Set A", platform_id="a")
    ports.add_intent(name="Fill", mix_ids=[mix.id])
    fill = CacheFill(ports)

    assert fill.fill_caches() == 1
    assert mix.id in ports.local_files
    assert ports.origin_calls == [mix.id]
    assert ports.prune_calls == 1
    assert ports.refresh_folder_calls == 1


def test_origin_fetch_capability_off_skips_origin() -> None:
    ports = _device_ports()
    ports.origin_fetch_enabled_flag = False
    mix = ports.add_mix(title="Off", platform_id="off")
    ports.add_intent(name="Fill", mix_ids=[mix.id])
    fill = CacheFill(ports)

    assert fill.fill_caches() == 0
    assert mix.id not in ports.local_files
    assert ports.origin_calls == []


def test_peer_copy_preferred_over_origin() -> None:
    laptop = _device_ports(priority=1)
    phone = _device_ports(priority=10)
    mix = laptop.add_mix(title="Shared", platform_id="peer")
    phone.mixes[mix.id] = mix
    phone.origin_bytes[mix.id] = laptop.origin_bytes[mix.id]
    intent = laptop.add_intent(name="Peer first", mix_ids=[mix.id])
    phone.intent_rows = list(laptop.intent_rows)
    phone.set_assignment(intent.id, phone.device_id, [mix.id], 3600)
    phone.set_assignment(intent.id, laptop.device_id, [mix.id], 3600)
    laptop.set_assignment(intent.id, phone.device_id, [mix.id], 3600)

    # Lower-priority peer already holds bytes.
    phone.local_files[mix.id] = b"from-phone"
    laptop.live_peers = [
        FakePeerHandle(
            device_id=phone.device_id,
            priority=phone.device_priority,
            name="phone",
            files=phone.local_files,
        )
    ]
    fill = CacheFill(laptop)
    fill.fill_caches()

    assert mix.id in laptop.local_files
    assert laptop.origin_calls == []


def test_preferred_origin_wait_until_peer_has_bytes() -> None:
    laptop = _device_ports(priority=1)
    phone = _device_ports(priority=10)
    head = laptop.add_mix(title="First", platform_id="first")
    tail = laptop.add_mix(title="Second", platform_id="second")
    for mix in (head, tail):
        phone.mixes[mix.id] = mix
        phone.origin_bytes[mix.id] = laptop.origin_bytes[mix.id]
    intent = laptop.add_intent(name="Progressive", mix_ids=[head.id, tail.id])
    for ports in (laptop, phone):
        ports.intent_rows = list(laptop.intent_rows)
        ports.set_assignment(intent.id, laptop.device_id, [head.id, tail.id], 7200)
        ports.set_assignment(intent.id, phone.device_id, [head.id, tail.id], 7200)

    laptop.local_files[head.id] = b"head"
    phone.live_peers = [
        FakePeerHandle(
            device_id=laptop.device_id,
            priority=laptop.device_priority,
            name="laptop",
            files=laptop.local_files,
        )
    ]
    phone_fill = CacheFill(phone)
    phone_fill.fill_caches()

    assert set(phone.local_files) == {head.id}
    assert phone.origin_calls == []
    assert tail.id not in phone.local_files


def test_origin_when_no_live_preferred_peer() -> None:
    phone = _device_ports(priority=10)
    mix = phone.add_mix(title="Commute", platform_id="commute")
    phone.add_intent(name="Commute plan", mix_ids=[mix.id])
    # No live peers → origin.
    fill = CacheFill(phone)
    fill.fill_caches()

    assert mix.id in phone.local_files
    assert phone.origin_calls == [mix.id]


def test_phone_only_mix_origin_fetches_on_phone() -> None:
    laptop = _device_ports(priority=1)
    phone = _device_ports(priority=10)
    shared = laptop.add_mix(title="Shared", platform_id="shared")
    phone_only = laptop.add_mix(title="Phone only", platform_id="phone-only")
    for mix in (shared, phone_only):
        phone.mixes[mix.id] = mix
        phone.origin_bytes[mix.id] = laptop.origin_bytes[mix.id]
    intent = laptop.add_intent(name="Phone heavy", mix_ids=[shared.id])
    laptop.set_assignment(intent.id, phone.device_id, [shared.id, phone_only.id], 7200)
    phone.intent_rows = list(laptop.intent_rows)
    phone.set_assignment(intent.id, laptop.device_id, [shared.id], 3600)
    phone.set_assignment(intent.id, phone.device_id, [shared.id, phone_only.id], 7200)

    laptop.live_peers = [
        FakePeerHandle(
            device_id=phone.device_id,
            priority=phone.device_priority,
            name="phone",
            files=phone.local_files,
        )
    ]
    phone.live_peers = [
        FakePeerHandle(
            device_id=laptop.device_id,
            priority=laptop.device_priority,
            name="laptop",
            files=laptop.local_files,
        )
    ]
    CacheFill(laptop).fill_caches()
    CacheFill(phone).fill_caches()

    assert shared.id in phone.local_files
    assert phone_only.id in phone.local_files
    assert phone_only.id in phone.origin_calls
    # Shared is laptop's preferred-origin job.
    assert phone.origin_calls.count(shared.id) == 0
    assert laptop.origin_calls.count(shared.id) == 1


def test_laptop_fill_nudges_phone_waiting_on_preferred() -> None:
    laptop = _device_ports(priority=1)
    phone = _device_ports(priority=10)
    first = laptop.add_mix(title="First", platform_id="nudge-first")
    second = laptop.add_mix(title="Second", platform_id="nudge-second")
    intent = laptop.add_intent(name="Nudge", mix_ids=[first.id, second.id])
    phone.mirror_catalog_from(laptop)
    for ports in (laptop, phone):
        ports.set_assignment(
            intent.id, laptop.device_id, [first.id, second.id], 7200
        )
        ports.set_assignment(
            intent.id, phone.device_id, [first.id, second.id], 7200
        )

    phone_fill = CacheFill(phone)
    laptop_fill = CacheFill(laptop)
    phone_handle = laptop.peer_handle_for(
        phone, name="phone", on_request_fill=phone_fill.request_fill
    )
    laptop.live_peers = [phone_handle]
    phone.live_peers = [phone.peer_handle_for(laptop, name="laptop")]

    phone_fill.fill_caches()
    assert phone.local_files == {}
    assert phone.origin_calls == []

    laptop_fill.fill_caches()
    phone_fill.wait_for_fill(timeout=5.0)

    assert set(laptop.local_files) == {first.id, second.id}
    assert set(phone.local_files) == {first.id, second.id}
    assert phone.origin_calls == []
    assert phone_handle.request_fill_calls


def test_urgency_orders_sooner_intent_before_later_mix() -> None:
    """Cross-intent fill starts the sooner Release first (locked start order)."""
    ports = _device_ports()
    ports.gate = threading.Event()
    a0 = ports.add_mix(title="A0", platform_id="a0")
    a1 = ports.add_mix(title="A1", platform_id="a1")
    b0 = ports.add_mix(title="B0", platform_id="b0")
    ports.add_intent(name="Alpha", mix_ids=[a0.id, a1.id])
    ports.add_intent(name="Bravo", mix_ids=[b0.id])
    ports.local_files[a0.id] = b"cached"
    ports.current_mix_id = a0.id
    ports.current_position_seconds = 3500.0
    # Cap origin pool to 1 so start order is observable.
    fill = CacheFill(ports)
    for sem in fill._origin_slots.values():
        while sem.acquire(blocking=False):
            pass
        sem.release()  # leave exactly one

    assert fill.request_fill() is True
    deadline_started = threading.Event()

    def _watch() -> None:
        while not ports.ensure_started:
            pass
        deadline_started.set()

    threading.Thread(target=_watch, daemon=True).start()
    assert deadline_started.wait(timeout=2.0)
    first_started = ports.ensure_started[0]
    # Bravo head (urgency 0) before Alpha's next (urgency ≈ 100).
    assert first_started == b0.id, (
        f"expected Bravo first, got {first_started}; started={ports.ensure_started}"
    )

    ports.gate.set()
    fill.wait_for_fill(timeout=5.0)
    assert set(ports.local_files) >= {a0.id, a1.id, b0.id}


def test_refresh_mid_fill_skips_stale_assignment_tail() -> None:
    ports = _device_ports()
    ports.gate = threading.Event()
    ports.entered_ensure = threading.Event()
    old = [ports.add_mix(title=f"Old {i}", platform_id=f"old-{i}") for i in range(3)]
    new = [ports.add_mix(title=f"New {i}", platform_id=f"new-{i}") for i in range(3)]
    intent = ports.add_intent(
        name="Refresh",
        mix_ids=[m.id for m in old],
        budget_seconds=3 * 3600,
    )
    fill = CacheFill(ports)

    assert fill.request_fill() is True
    assert ports.entered_ensure.wait(timeout=2.0)

    # Swap assignment mid-pass to a disjoint sequence.
    ports.set_assignment(
        intent.id,
        ports.device_id,
        [m.id for m in new],
        3 * 3600,
    )
    fill.request_fill()
    ports.gate.set()
    fill.wait_for_fill(timeout=5.0)

    # New assignment filled; stale tail beyond the in-flight pool did not start.
    assert set(ports.local_files) >= {m.id for m in new}
    stale_beyond = {m.id for m in old[ORIGIN_DOWNLOADS_PER_PLATFORM:]}
    assert not stale_beyond.intersection(ports.ensure_started), (
        f"stale tail fetched: {stale_beyond & set(ports.ensure_started)}"
    )
    assert not stale_beyond.intersection(ports.local_files)


def test_origin_pool_two_per_platform_and_cross_platform() -> None:
    ports = _device_ports()
    ports.gate = threading.Event()
    sc = [
        ports.add_mix(
            title=f"SC {i}",
            platform_id=f"sc-{i}",
            platform=Platform.SOUNDCLOUD,
        )
        for i in range(3)
    ]
    bc = ports.add_mix(
        title="BC 0",
        platform_id="bc-0",
        platform=Platform.BANDCAMP,
    )
    ports.add_intent(
        name="Pool",
        mix_ids=[m.id for m in sc] + [bc.id],
        budget_seconds=4 * 3600,
    )
    fill = CacheFill(ports)
    saw_capacity = threading.Event()

    def _watch() -> None:
        while True:
            if (
                ports.peak_by_platform.get("soundcloud", 0)
                >= ORIGIN_DOWNLOADS_PER_PLATFORM
                and ports.peak_by_platform.get("bandcamp", 0) >= 1
            ):
                saw_capacity.set()
                return

    threading.Thread(target=_watch, daemon=True).start()
    assert fill.request_fill() is True
    assert saw_capacity.wait(timeout=2.0), (
        f"peaks={ports.peak_by_platform} started={ports.ensure_started}"
    )
    assert ports.peak_by_platform["soundcloud"] == ORIGIN_DOWNLOADS_PER_PLATFORM
    sc_started = [mid for mid in ports.ensure_started if mid in {m.id for m in sc}]
    assert len(sc_started) == ORIGIN_DOWNLOADS_PER_PLATFORM

    ports.gate.set()
    fill.wait_for_fill(timeout=5.0)
    assert ports.peak_by_platform["soundcloud"] == ORIGIN_DOWNLOADS_PER_PLATFORM


def test_peer_pool_caps_concurrent_copies() -> None:
    """Peer GET bodies stay on the heap; fill must not run unbounded peer copies."""
    laptop = _device_ports(priority=1)
    phone = _device_ports(priority=10)
    mixes = [
        laptop.add_mix(title=f"Peer {i}", platform_id=f"peer-cap-{i}")
        for i in range(PEER_COPIES + 3)
    ]
    for mix in mixes:
        phone.mixes[mix.id] = mix
        phone.local_files[mix.id] = b"peer-audio"
    laptop.add_intent(name="Peer pool", mix_ids=[m.id for m in mixes])
    laptop.live_peers = [
        FakePeerHandle(
            device_id=phone.device_id,
            priority=phone.device_priority,
            name="phone",
            files=phone.local_files,
        )
    ]
    laptop.gate = threading.Event()
    fill = CacheFill(laptop)
    saw_cap = threading.Event()

    def _watch() -> None:
        while True:
            if laptop.peak_peer_copies >= PEER_COPIES:
                saw_cap.set()
                return

    threading.Thread(target=_watch, daemon=True).start()
    assert fill.request_fill() is True
    assert saw_cap.wait(timeout=2.0), (
        f"peak_peer={laptop.peak_peer_copies} started={laptop.ensure_started}"
    )
    assert laptop.peak_peer_copies == PEER_COPIES
    assert len(laptop.ensure_started) == PEER_COPIES

    laptop.gate.set()
    fill.wait_for_fill(timeout=5.0)
    assert laptop.peak_peer_copies == PEER_COPIES
    assert set(laptop.local_files) >= {m.id for m in mixes}


def test_removed_file_refetched_on_next_pass() -> None:
    ports = _device_ports()
    mix = ports.add_mix(title="Again", platform_id="again")
    ports.add_intent(name="Again plan", mix_ids=[mix.id])
    fill = CacheFill(ports)
    fill.fill_caches()
    assert ports.origin_calls == [mix.id]

    del ports.local_files[mix.id]
    fill.fill_caches()

    assert mix.id in ports.local_files
    assert ports.origin_calls == [mix.id, mix.id]


def test_fill_refetches_played_still_assigned() -> None:
    ports = _device_ports()
    first = ports.add_mix(title="Played", platform_id="played-keep", played=True)
    second = ports.add_mix(title="Next", platform_id="next-keep")
    ports.add_intent(name="Long keep", mix_ids=[first.id, second.id])
    fill = CacheFill(ports)
    fill.fill_caches()
    del ports.local_files[first.id]
    ports.origin_calls.clear()

    fill.fill_caches()

    assert first.id in ports.local_files
    assert first.id in ports.origin_calls


def test_rejected_mix_skipped_for_fill() -> None:
    ports = _device_ports()
    good = ports.add_mix(title="Good", platform_id="good")
    bad = ports.add_mix(title="Bad", platform_id="bad", rejected=True)
    ports.add_intent(name="Reject skip", mix_ids=[good.id, bad.id])
    fill = CacheFill(ports)
    fill.fill_caches()

    assert good.id in ports.local_files
    assert bad.id not in ports.local_files
    assert bad.id not in ports.origin_calls


def test_fill_records_failed_and_continues() -> None:
    ports = _device_ports()
    broken = ports.add_mix(title="Broken", platform_id="broken")
    ok = ports.add_mix(title="Ok", platform_id="ok")
    ports.origin_failures[broken.id] = f"no bytes for {broken.url}"
    ports.add_intent(name="Fail", mix_ids=[broken.id, ok.id])
    fill = CacheFill(ports)
    fill.fill_caches()

    assert fill.cache_failure(broken.id) is not None
    assert "no bytes for" in (fill.cache_failure(broken.id) or "")
    assert ok.id in ports.local_files
    assert broken.id not in ports.local_files


def test_end_of_pass_invokes_prune_and_folders() -> None:
    ports = _device_ports()
    mix = ports.add_mix(title="Folder", platform_id="folder")
    ports.add_intent(name="Folder plan", mix_ids=[mix.id])
    # Orphan file should be pruned.
    orphan = uuid4()
    ports.local_files[orphan] = b"orphan"
    fill = CacheFill(ports)
    fill.fill_caches()

    assert ports.prune_calls == 1
    assert ports.refresh_folder_calls == 1
    assert orphan not in ports.local_files
    assert mix.id in ports.local_files


def test_metered_origin_stays_within_current_and_one_ahead() -> None:
    ports = _device_ports()
    first = ports.add_mix(title="M1", platform_id="m1")
    second = ports.add_mix(title="M2", platform_id="m2")
    third = ports.add_mix(title="M3", platform_id="m3")
    ports.add_intent(name="Metered", mix_ids=[first.id, second.id, third.id])
    ports.metered = True
    ports.current_mix_id = first.id
    fill = CacheFill(ports)
    fill.fill_caches()

    assert set(ports.local_files) == {first.id, second.id}
    assert third.id not in ports.origin_calls


def test_metered_includes_resumed_current_mix() -> None:
    ports = _device_ports()
    first = ports.add_mix(title="R1", platform_id="r1")
    second = ports.add_mix(title="R2", platform_id="r2")
    third = ports.add_mix(title="R3", platform_id="r3")
    ports.add_intent(name="Resume", mix_ids=[first.id, second.id, third.id])
    ports.metered = True
    ports.current_mix_id = second.id
    fill = CacheFill(ports)
    fill.fill_caches()

    assert set(ports.local_files) == {second.id, third.id}
    assert first.id not in ports.origin_calls


def test_existing_files_stay_when_metered() -> None:
    ports = _device_ports()
    mixes = [ports.add_mix(title=f"S{i}", platform_id=f"s{i}") for i in range(1, 4)]
    ports.add_intent(name="Surplus", mix_ids=[m.id for m in mixes])
    fill = CacheFill(ports)
    fill.fill_caches()
    assert set(ports.local_files) == {m.id for m in mixes}

    ports.metered = True
    ports.current_mix_id = mixes[0].id
    ports.origin_calls.clear()
    fill.fill_caches()

    assert set(ports.local_files) == {m.id for m in mixes}
    assert ports.origin_calls == []


def test_fill_now_origin_fetches_despite_preferred_peer_wait() -> None:
    """Fill now must origin-fetch when the preferred Peer is live but has no bytes.

    Python laptop + live Rust Peer otherwise leaves Explore's next File pending.
    """
    laptop = _device_ports(priority=1)
    phone = _device_ports(priority=10)
    head = laptop.add_mix(title="Now", platform_id="now")
    nxt = laptop.add_mix(title="Next", platform_id="next")
    phone.mixes[head.id] = head
    phone.mixes[nxt.id] = nxt
    phone.origin_bytes[head.id] = laptop.origin_bytes[head.id]
    phone.origin_bytes[nxt.id] = laptop.origin_bytes[nxt.id]
    intent = laptop.add_intent(name="Explore", mix_ids=[head.id, nxt.id])
    for ports in (laptop, phone):
        ports.intent_rows = list(laptop.intent_rows)
        ports.set_assignment(intent.id, laptop.device_id, [head.id, nxt.id], 7200)
        ports.set_assignment(intent.id, phone.device_id, [head.id, nxt.id], 7200)

    laptop.local_files[head.id] = b"head"
    phone.live_peers = [
        FakePeerHandle(
            device_id=laptop.device_id,
            priority=laptop.device_priority,
            name="laptop",
            files=laptop.local_files,
        )
    ]
    phone_fill = CacheFill(phone)
    phone_fill.fill_caches()
    assert nxt.id not in phone.local_files
    assert phone.origin_calls == []

    phone_fill.fill_caches(override_intent_id=intent.id)
    assert nxt.id in phone.local_files
    assert nxt.id in phone.origin_calls


def test_fill_now_tops_one_intent_once_then_cap_returns() -> None:
    ports = _device_ports()
    first = ports.add_mix(title="F1", platform_id="f1")
    second = ports.add_mix(title="F2", platform_id="f2")
    third = ports.add_mix(title="F3", platform_id="f3")
    intent = ports.add_intent(
        name="Fill now", mix_ids=[first.id, second.id, third.id]
    )
    ports.metered = True
    ports.current_mix_id = first.id
    fill = CacheFill(ports)
    fill.fill_caches()
    assert set(ports.local_files) == {first.id, second.id}

    ports.local_files.clear()
    ports.origin_calls.clear()
    fill.fill_caches(override_intent_id=intent.id)
    assert set(ports.local_files) == {first.id, second.id, third.id}

    del ports.local_files[third.id]
    ports.origin_calls.clear()
    fill.fill_caches()
    assert set(ports.local_files) == {first.id, second.id}
    assert third.id not in ports.origin_calls


def test_fill_all_tops_every_intent_once_then_cap_returns() -> None:
    ports = _device_ports()
    a = [ports.add_mix(title=f"A{i}", platform_id=f"a{i}") for i in range(1, 4)]
    b = [ports.add_mix(title=f"B{i}", platform_id=f"b{i}") for i in range(1, 4)]
    ports.add_intent(name="All A", mix_ids=[m.id for m in a])
    ports.add_intent(name="All B", mix_ids=[m.id for m in b])
    ports.metered = True
    ports.current_mix_id = a[0].id
    fill = CacheFill(ports)
    fill.fill_caches()
    assert set(ports.local_files) == {a[0].id, a[1].id, b[0].id, b[1].id}

    ports.local_files.clear()
    ports.origin_calls.clear()
    fill.fill_caches(override_all_intents=True)
    assert set(ports.local_files) == {m.id for m in a + b}

    for mix in (a[2], b[2]):
        del ports.local_files[mix.id]
    ports.origin_calls.clear()
    fill.fill_caches()
    assert set(ports.local_files) == {a[0].id, a[1].id, b[0].id, b[1].id}
    assert a[2].id not in ports.origin_calls
    assert b[2].id not in ports.origin_calls


def test_peer_copy_ignores_metered_cap() -> None:
    laptop = _device_ports(priority=1)
    phone = _device_ports(priority=10)
    mixes = [
        laptop.add_mix(title=f"Mix {n}", platform_id=f"peer-{n}") for n in range(1, 4)
    ]
    for mix in mixes:
        phone.mixes[mix.id] = mix
        phone.origin_bytes[mix.id] = laptop.origin_bytes[mix.id]
    intent = laptop.add_intent(name="Peer metered", mix_ids=[m.id for m in mixes])
    for ports in (laptop, phone):
        ports.intent_rows = list(laptop.intent_rows)
        ports.set_assignment(
            intent.id, laptop.device_id, [m.id for m in mixes], 10800
        )
        ports.set_assignment(
            intent.id, phone.device_id, [m.id for m in mixes], 10800
        )
    for mix in mixes:
        laptop.local_files[mix.id] = laptop.origin_bytes[mix.id]
    phone.metered = True
    phone.current_mix_id = mixes[0].id
    phone.live_peers = [
        FakePeerHandle(
            device_id=laptop.device_id,
            priority=laptop.device_priority,
            name="laptop",
            files=laptop.local_files,
        )
    ]
    CacheFill(phone).fill_caches()

    assert set(phone.local_files) == {m.id for m in mixes}
    assert phone.origin_calls == []


def test_metered_advancing_current_makes_next_actionable() -> None:
    ports = _device_ports()
    first = ports.add_mix(title="W1", platform_id="w1")
    second = ports.add_mix(title="W2", platform_id="w2")
    third = ports.add_mix(title="W3", platform_id="w3")
    ports.add_intent(name="Advance", mix_ids=[first.id, second.id, third.id])
    ports.metered = True
    ports.current_mix_id = first.id
    fill = CacheFill(ports)
    fill.fill_caches()
    assert set(ports.local_files) == {first.id, second.id}

    ports.origin_calls.clear()
    ports.current_mix_id = second.id
    fill.fill_caches()

    assert set(ports.local_files) == {first.id, second.id, third.id}
    assert ports.origin_calls == [third.id]


def test_unmetered_refills_deferred_pending() -> None:
    ports = _device_ports()
    first = ports.add_mix(title="U1", platform_id="u1")
    second = ports.add_mix(title="U2", platform_id="u2")
    third = ports.add_mix(title="U3", platform_id="u3")
    ports.add_intent(name="Unmetered", mix_ids=[first.id, second.id, third.id])
    ports.metered = True
    ports.current_mix_id = first.id
    fill = CacheFill(ports)
    fill.fill_caches()
    assert set(ports.local_files) == {first.id, second.id}

    ports.origin_calls.clear()
    ports.metered = False
    fill.fill_caches()

    assert set(ports.local_files) == {first.id, second.id, third.id}
    assert ports.origin_calls == [third.id]


def test_request_fill_after_idle_restores_missing_file() -> None:
    ports = _device_ports()
    mix = ports.add_mix(title="Boot", platform_id="boot")
    ports.add_intent(name="Boot fill", mix_ids=[mix.id])
    fill = CacheFill(ports)
    fill.fill_caches()
    del ports.local_files[mix.id]
    ports.origin_calls.clear()
    assert fill.fill_in_progress is False

    assert fill.request_fill() is True
    fill.wait_for_fill(timeout=5.0)

    assert mix.id in ports.local_files
    assert ports.origin_calls == [mix.id]


def test_failure_marks_cache_and_playlog_sections() -> None:
    ports = _device_ports()
    broken = ports.add_mix(title="Broken mark", platform_id="broken-mark")
    ports.origin_failures[broken.id] = f"no bytes for {broken.url}"
    ports.add_intent(name="Fail mark", mix_ids=[broken.id])
    fill = CacheFill(ports)
    fill.fill_caches()

    assert fill.cache_failure(broken.id) is not None
    flat = [section for batch in ports.marked_sections for section in batch]
    assert UIViewSection.CACHE in flat
    assert UIViewSection.PLAYLOG in flat
