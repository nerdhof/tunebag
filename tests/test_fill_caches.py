"""DeviceAgent fill wiring smoke (policy locked in test_cache_fill_policy)."""

from __future__ import annotations

import threading
from pathlib import Path
from uuid import UUID

from tunebag.agent import DeviceAgent
from tunebag.domain import Platform, Stars
from tunebag.source import FakeSource


def _pair(
    tmp_path: Path,
    *,
    source: FakeSource | None = None,
) -> tuple[DeviceAgent, DeviceAgent, FakeSource]:
    src = source or FakeSource()
    laptop = DeviceAgent(
        "laptop",
        priority=1,
        source=src,
        data_dir=tmp_path / "laptop",
    )
    phone = DeviceAgent(
        "phone",
        priority=10,
        source=src,
        data_dir=tmp_path / "phone",
    )
    laptop.connect(phone)
    phone.pair(laptop.pairing_payload())
    return laptop, phone, src


def _add_mix(
    agent: DeviceAgent,
    source: FakeSource,
    *,
    title: str,
    duration_seconds: int,
    platform_id: str,
    tags: list[str] | None = None,
    stars: Stars | None = None,
    audio: bytes | None = None,
) -> UUID:
    url = f"https://example.com/{platform_id}"
    source.bytes_by_url[url] = (
        audio if audio is not None else f"audio:{platform_id}".encode()
    )
    mix = agent.add_mix(
        title=title,
        url=url,
        duration_seconds=duration_seconds,
        platform=Platform.SOUNDCLOUD,
        platform_id=platform_id,
        artist_name="DJ Example",
    )
    if tags is not None:
        agent.tag_mix(mix.id, tags)
    if stars is not None:
        agent.rate_mix(mix.id, stars)
    return mix.id


def test_sync_fills_caches_from_peer(tmp_path: Path) -> None:
    """sync(fill=True) reaches Cache fill and copies from a Peer."""
    laptop, phone, source = _pair(tmp_path)
    mix_id = _add_mix(
        laptop,
        source,
        title="After sync",
        duration_seconds=3600,
        platform_id="after-sync",
        stars=Stars.FIVE,
    )
    laptop.create_intent(
        "Sync fill",
        seed=1,
        device_hours=[
            (phone.device_id, 3600),
            (laptop.device_id, 3600),
        ],
    )
    laptop.fill_caches()
    source.fetch_calls.clear()

    phone.sync()

    assert [m.id for m in phone.files()] == [mix_id]
    assert source.fetch_calls == []


def test_remote_mark_played_fills_peer_assignment_from_hours(tmp_path: Path) -> None:
    """In-proc auto-sync after remote Played fillup kicks peer fill for new Assignment hours."""
    source = FakeSource()
    laptop = DeviceAgent(
        "laptop",
        priority=1,
        source=source,
        data_dir=tmp_path / "laptop",
    )
    # Phone has no origin bytes: fill after remote Sequence/Assignment must peer-copy.
    phone = DeviceAgent(
        "phone",
        priority=10,
        source=FakeSource(),
        data_dir=tmp_path / "phone",
    )
    laptop.connect(phone)
    phone.pair(laptop.pairing_payload())

    for n in range(1, 4):
        _add_mix(
            laptop,
            source,
            title=f"Hour {n}",
            duration_seconds=3600,
            platform_id=f"hour-{n}",
            stars=Stars.FIVE,
        )
    intent = laptop.create_intent(
        "Hours demand",
        seed=1,
        device_hours=[
            (phone.device_id, 3600),
            (laptop.device_id, 10800),
        ],
    )
    laptop.wait_for_fill()
    laptop.wait_for_sync()
    phone.wait_for_sync()
    phone.wait_for_fill()

    phone_asg = phone.assignment(intent.id, phone.device_id)
    assert phone_asg is not None
    assert len(phone_asg.mix_ids) == 1
    head = phone_asg.mix_ids[0]
    assert head in {m.id for m in phone.files()}

    laptop.mark_played(head)
    laptop.wait_for_sync()
    phone.wait_for_sync()
    phone.wait_for_fill()

    phone_asg = phone.assignment(intent.id, phone.device_id)
    assert phone_asg is not None
    assert phone_asg.mix_ids
    assert head not in phone_asg.mix_ids
    assert set(phone_asg.mix_ids).issubset({m.id for m in phone.files()})


def test_mark_played_peer_sees_sequence_without_played_at_head(tmp_path: Path) -> None:
    """After remote Played + fillup, peer Sequence head advances (shared Sequence)."""
    laptop, phone, source = _pair(tmp_path)
    for n in range(1, 4):
        _add_mix(
            laptop,
            source,
            title=f"Seq {n}",
            duration_seconds=3600,
            platform_id=f"seq-{n}",
            stars=Stars.FIVE,
        )
    intent = laptop.create_intent(
        "Sequence head",
        seed=1,
        device_hours=[
            (phone.device_id, 7200),
            (laptop.device_id, 10800),
        ],
    )
    laptop.wait_for_fill()
    laptop.wait_for_sync()
    phone.wait_for_sync()

    head = laptop.sequence(intent.id).entries[0].mix_id
    assert phone.sequence(intent.id).entries[0].mix_id == head

    laptop.mark_played(head)
    laptop.wait_for_sync()
    phone.wait_for_sync()

    assert phone.catalog.mixes[head].played is True
    assert laptop.sequence(intent.id).entries[0].mix_id != head
    assert phone.sequence(intent.id).entries[0].mix_id != head


def test_mark_played_coalesces_fill_while_background_running(tmp_path: Path) -> None:
    """mark_played → request_fill coalesces onto an in-flight background fill."""
    gate = threading.Event()
    fetch_started = threading.Event()
    fetch_urls: list[str] = []

    class GatedSource(FakeSource):
        def fetch_bytes(self, source_url: str, *, on_progress=None) -> bytes:
            fetch_urls.append(source_url)
            fetch_started.set()
            assert gate.wait(timeout=5.0), "fill gate was not released"
            return super().fetch_bytes(source_url, on_progress=on_progress)

    source = GatedSource()
    laptop = DeviceAgent(
        "laptop",
        priority=1,
        source=source,  # type: ignore[arg-type]
        data_dir=tmp_path / "played-coalesce",
    )
    for n in range(1, 5):
        _add_mix(
            laptop,
            source,
            title=f"Played {n}",
            duration_seconds=3600,
            platform_id=f"played-{n}",
            stars=Stars.FIVE,
        )
    intent = laptop.create_intent(
        "Played coalesce",
        seed=1,
        device_hours=[(laptop.device_id, 7200)],
    )
    assert laptop.fill_in_progress is True
    assert fetch_started.wait(timeout=2.0)

    before = laptop.assignment(intent.id)
    assert before is not None
    head = before.mix_ids[0]
    threading.Timer(0.05, gate.set).start()
    laptop.mark_played(head)
    laptop.wait_for_fill(timeout=5.0)

    after = laptop.assignment(intent.id)
    assert after is not None
    assert laptop.catalog.mixes[head].played
    cached = {m.id for m in laptop.files()}
    assert set(after.mix_ids).issubset(cached)
    # One origin call per URL (no second pool racing duplicate fetches).
    assert len(fetch_urls) == len(set(fetch_urls))


def test_retire_keeps_played_file_while_still_assigned(tmp_path: Path) -> None:
    """Retire-delete must not drop played bytes that remain on the assignment."""
    laptop, _phone, source = _pair(tmp_path)
    first = _add_mix(
        laptop,
        source,
        title="Alpha keep",
        duration_seconds=3600,
        platform_id="alpha-keep",
        stars=Stars.FIVE,
    )
    second = _add_mix(
        laptop,
        source,
        title="Beta keep",
        duration_seconds=3600,
        platform_id="beta-keep",
        stars=Stars.FIVE,
    )
    intent = laptop.create_intent(
        "Retire keep",
        seed=1,
        device_hours=[(laptop.device_id, 7200)],
    )
    laptop.wait_for_fill()
    assignment = laptop.assignment(intent.id)
    assert assignment is not None
    head = assignment.mix_ids[0]
    other = first if head == second else second
    laptop.play(intent.id, head)
    laptop.mark_played()
    laptop.wait_for_fill()
    laptop.stop()

    after = laptop.assignment(intent.id)
    assert after is not None
    assert head in after.mix_ids
    assert other in after.mix_ids
    assert {m.id for m in laptop.files()} >= {head, other}

    laptop._delete_retired_file_if_replaced(head)
    assert head in {m.id for m in laptop.files()}
