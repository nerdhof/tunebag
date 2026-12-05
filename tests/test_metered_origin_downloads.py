"""DeviceAgent Metered flag + re-kick wiring (policy in test_cache_fill_policy)."""

from __future__ import annotations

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
) -> UUID:
    url = f"https://example.com/{platform_id}"
    source.bytes_by_url[url] = f"audio:{platform_id}".encode()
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


def _three_hour_plan(
    laptop: DeviceAgent, source: FakeSource, *, name: str
) -> tuple[UUID, UUID, UUID, UUID]:
    for n in range(1, 4):
        _add_mix(
            laptop,
            source,
            title=f"Mix {n}",
            duration_seconds=3600,
            platform_id=f"{name}-{n}",
            stars=Stars.FIVE if n < 3 else Stars.FOUR,
        )
    intent = laptop.create_intent(
        name,
        seed=1,
        device_hours=[(laptop.device_id, 10800)],
    )
    laptop.wait_for_fill()
    for mix in list(laptop.files()):
        laptop.remove_local_file(mix.id)
    source.fetch_calls.clear()
    assignment = laptop.assignment(intent.id)
    assert assignment is not None
    assert len(assignment.mix_ids) == 3
    a, b, c = assignment.mix_ids
    return intent.id, a, b, c


def test_simulated_switch_marks_link_metered(tmp_path: Path) -> None:
    laptop = DeviceAgent(
        "laptop",
        priority=1,
        source=FakeSource(),
        data_dir=tmp_path / "laptop",
    )
    assert laptop.is_metered() is False

    laptop.set_metered(True)

    assert laptop.is_metered() is True
    laptop.set_metered(False)
    assert laptop.is_metered() is False


def test_set_current_mix_rekicks_fill(tmp_path: Path) -> None:
    """set_current_mix delegates a fill re-kick so the new Metered window fills."""
    laptop, _phone, source = _pair(tmp_path)
    _intent_id, first, second, third = _three_hour_plan(
        laptop, source, name="Advance window"
    )

    laptop.set_metered(True)
    laptop.set_current_mix(first)
    laptop.fill_caches()
    assert {m.id for m in laptop.files()} == {first, second}

    source.fetch_calls.clear()
    laptop.set_current_mix(second)
    laptop.wait_for_fill()

    assert {m.id for m in laptop.files()} == {first, second, third}
    assert source.fetch_calls == [laptop.catalog.mixes[third].url]


def test_unmetered_toggle_rekicks_fill(tmp_path: Path) -> None:
    """set_metered(False) re-kicks fill so deferred gaps become actionable."""
    laptop, _phone, source = _pair(tmp_path)
    _intent_id, first, second, third = _three_hour_plan(
        laptop, source, name="Unmetered kick"
    )

    laptop.set_metered(True)
    laptop.set_current_mix(first)
    laptop.fill_caches()
    assert {m.id for m in laptop.files()} == {first, second}

    source.fetch_calls.clear()
    laptop.set_metered(False)
    laptop.wait_for_fill()

    assert {m.id for m in laptop.files()} == {first, second, third}
    assert source.fetch_calls == [laptop.catalog.mixes[third].url]
