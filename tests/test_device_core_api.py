"""Device core API façade: playable paths, signals, origin_fetch capability."""

from __future__ import annotations

from datetime import datetime, timedelta
from pathlib import Path

from tunebag.device_core_api import DeviceCoreApi, PlayableNotReady, PlayablePath
from tunebag.domain import Platform, Stars
from tunebag.events import EventType
from tunebag.source import FakeSource


class FakeClock:
    def __init__(self, start: datetime | None = None) -> None:
        self._now = start or datetime(2024, 6, 1, 12, 0, 0)

    def __call__(self) -> datetime:
        return self._now

    def advance(self, seconds: float) -> None:
        self._now += timedelta(seconds=seconds)


def _shell(
    tmp_path: Path,
    source: FakeSource,
    *,
    origin_fetch: bool = True,
    clock: FakeClock | None = None,
) -> DeviceCoreApi:
    clk = clock or FakeClock()
    return DeviceCoreApi.from_data_dir(
        "shell",
        tmp_path / "shell",
        source=source,
        clock=clk,
        origin_fetch=origin_fetch,
    )


def _one_local_mix(shell: DeviceCoreApi, source: FakeSource) -> tuple[object, object]:
    url = "https://example.com/core-a"
    source.bytes_by_url[url] = b"audio:core-a"
    mix = shell.add_mix(
        title="Core A",
        url=url,
        duration_seconds=120,
        platform=Platform.SOUNDCLOUD,
        platform_id="core-a",
        artist_name="DJ Example",
    )
    shell.rate_mix(mix.id, Stars.FIVE)
    intent = shell.create_intent(
        "Play",
        seed=1,
        device_hours=[(shell.device_id, 3600)],
    )
    shell.fill_caches()
    return mix, intent


def test_playable_path_returns_local_file_when_cached(tmp_path: Path) -> None:
    source = FakeSource()
    shell = _shell(tmp_path, source)
    mix, intent = _one_local_mix(shell, source)

    result = shell.playable_path(intent.id, mix.id, timeline_seconds=0.0)

    assert isinstance(result, PlayablePath)
    assert result.path.is_file()
    assert result.start_seconds == 0.0


def test_playable_path_not_ready_without_local_file(tmp_path: Path) -> None:
    source = FakeSource()
    shell = _shell(tmp_path, source, origin_fetch=False)
    url = "https://example.com/missing"
    source.bytes_by_url[url] = b"audio:missing"
    mix = shell.add_mix(
        title="Missing",
        url=url,
        duration_seconds=60,
        platform=Platform.SOUNDCLOUD,
        platform_id="missing",
        artist_name="DJ Example",
    )
    shell.rate_mix(mix.id, Stars.FIVE)
    intent = shell.create_intent(
        "Play",
        seed=1,
        device_hours=[(shell.device_id, 3600)],
    )
    shell.wait_for_fill()

    result = shell.playable_path(intent.id, mix.id)

    assert isinstance(result, PlayableNotReady)


def test_report_playhead_matches_agent_path(tmp_path: Path) -> None:
    source = FakeSource()
    shell = _shell(tmp_path, source)
    mix, intent = _one_local_mix(shell, source)
    shell.begin_transport(intent.id, mix.id)

    head = shell.report_playhead(42.5)

    assert head.position_seconds == 42.5
    assert shell.catalog.playheads[mix.id].position_seconds == 42.5
    assert any(e.type is EventType.PLAYHEAD for e in shell.export_events())


def test_origin_fetch_off_skips_origin_on_lone_device(tmp_path: Path) -> None:
    source = FakeSource()
    shell = _shell(tmp_path, source, origin_fetch=False)
    assert shell.capabilities().origin_fetch is False
    url = "https://example.com/no-origin"
    source.bytes_by_url[url] = b"audio:no-origin"
    mix = shell.add_mix(
        title="Lonely",
        url=url,
        duration_seconds=60,
        platform=Platform.SOUNDCLOUD,
        platform_id="no-origin",
        artist_name="DJ Example",
    )
    shell.rate_mix(mix.id, Stars.FIVE)
    shell.create_intent(
        "Play",
        seed=1,
        device_hours=[(shell.device_id, 3600)],
    )
    source.fetch_calls.clear()

    shell.fill_caches()

    assert source.fetch_calls == []
    not_ready = shell.playable_path(shell.intents()[0].id, mix.id)
    assert isinstance(not_ready, PlayableNotReady)
    assert "no local file" in not_ready.reason


def test_origin_fetch_off_peer_fill_still_works(tmp_path: Path) -> None:
    source = FakeSource()
    clk = FakeClock()
    laptop = DeviceCoreApi.from_data_dir(
        "laptop",
        tmp_path / "laptop",
        source=source,
        clock=clk,
        priority=1,
        origin_fetch=True,
    )
    phone = DeviceCoreApi.from_data_dir(
        "phone",
        tmp_path / "phone",
        source=source,
        clock=clk,
        priority=10,
        origin_fetch=False,
    )
    laptop.connect(phone)
    phone.pair(laptop.pairing_payload())
    url = "https://example.com/peer-only"
    source.bytes_by_url[url] = b"audio:peer-only"
    mix = laptop.add_mix(
        title="Peer only",
        url=url,
        duration_seconds=60,
        platform=Platform.SOUNDCLOUD,
        platform_id="peer-only",
        artist_name="DJ Example",
    )
    laptop.rate_mix(mix.id, Stars.FIVE)
    laptop.create_intent(
        "Play",
        seed=1,
        device_hours=[
            (laptop.device_id, 3600),
            (phone.device_id, 3600),
        ],
    )
    laptop.wait_for_sync()
    phone.wait_for_sync()
    laptop.fill_caches()
    laptop.wait_for_fill()
    assert isinstance(
        laptop.playable_path(laptop.intents()[0].id, mix.id), PlayablePath
    )
    source.fetch_calls.clear()

    phone.sync()
    phone.wait_for_fill()
    assert [m.id for m in phone._agent.files()] == [mix.id]

    assert source.fetch_calls == []
    intent_id = phone.intents()[0].id
    result = phone.playable_path(intent_id, mix.id)
    assert isinstance(result, PlayablePath)
    assert result.path.is_file()


def test_report_release_end_matches_natural_end_events(tmp_path: Path) -> None:
    source = FakeSource()
    shell = _shell(tmp_path, source)
    mix, intent = _one_local_mix(shell, source)
    shell.begin_transport(intent.id, mix.id)
    duration = float(mix.duration_seconds)

    shell.report_playhead(duration)
    shell.report_release_end()

    assert shell.catalog.mixes[mix.id].played
    types = {e.type for e in shell.export_events()}
    assert EventType.PLAYHEAD in types
    assert EventType.LAST_HEARD in types
    assert EventType.PLAYED in types


def test_skip_stays_shell_playback(tmp_path: Path) -> None:
    source = FakeSource()
    shell = _shell(tmp_path, source)
    url_a = "https://example.com/shell-skip-a"
    url_b = "https://example.com/shell-skip-b"
    source.bytes_by_url[url_a] = b"a"
    source.bytes_by_url[url_b] = b"b"
    mix_a = shell.add_mix(
        title="A",
        url=url_a,
        duration_seconds=60,
        platform=Platform.SOUNDCLOUD,
        platform_id="shell-skip-a",
        artist_name="DJ Example",
    )
    mix_b = shell.add_mix(
        title="B",
        url=url_b,
        duration_seconds=60,
        platform=Platform.SOUNDCLOUD,
        platform_id="shell-skip-b",
        artist_name="DJ Example",
    )
    shell.rate_mix(mix_a.id, Stars.FIVE)
    shell.rate_mix(mix_b.id, Stars.FIVE)
    intent = shell.create_intent(
        "Play",
        seed=3,
        device_hours=[(shell.device_id, 7200)],
    )
    shell.fill_caches()
    shell.begin_transport(intent.id, mix_a.id)
    assert shell._agent._shell_playback is True

    next_mix = shell.skip(intent.id)

    assert shell._agent._shell_playback is True
    assert next_mix.id == mix_b.id
    assert shell._agent._current_mix_id == mix_b.id


def test_pause_and_seek_emit_playhead(tmp_path: Path) -> None:
    source = FakeSource()
    shell = _shell(tmp_path, source)
    mix, intent = _one_local_mix(shell, source)
    shell.begin_transport(intent.id, mix.id)
    shell.report_playhead(10.0)

    shell.pause(position_seconds=25.0)
    shell.seek(30.0)

    assert shell.catalog.playheads[mix.id].position_seconds == 30.0
    playheads = [
        e for e in shell.export_events() if e.type is EventType.PLAYHEAD
    ]
    assert len(playheads) >= 2


def test_release_end_auto_continue_stays_shell_playback(tmp_path: Path) -> None:
    source = FakeSource()
    shell = _shell(tmp_path, source)
    url_a = "https://example.com/end-a"
    url_b = "https://example.com/end-b"
    source.bytes_by_url[url_a] = b"a"
    source.bytes_by_url[url_b] = b"b"
    mix_a = shell.add_mix(
        title="A",
        url=url_a,
        duration_seconds=60,
        platform=Platform.SOUNDCLOUD,
        platform_id="end-a",
        artist_name="DJ Example",
    )
    mix_b = shell.add_mix(
        title="B",
        url=url_b,
        duration_seconds=60,
        platform=Platform.SOUNDCLOUD,
        platform_id="end-b",
        artist_name="DJ Example",
    )
    shell.rate_mix(mix_a.id, Stars.FIVE)
    shell.rate_mix(mix_b.id, Stars.FIVE)
    intent = shell.create_intent(
        "Play",
        seed=5,
        device_hours=[(shell.device_id, 7200)],
    )
    shell.fill_caches()
    shell.begin_transport(intent.id, mix_a.id)
    shell.report_playhead(60.0)
    shell.report_release_end()

    assert shell._agent._shell_playback is True
    assert shell._agent._current_mix_id == mix_b.id


def test_playlog_delegates_retained_previous(tmp_path: Path) -> None:
    source = FakeSource()
    clk = FakeClock()
    shell = _shell(tmp_path, source, clock=clk)
    url_a = "https://example.com/pl-a"
    url_b = "https://example.com/pl-b"
    source.bytes_by_url[url_a] = b"a"
    source.bytes_by_url[url_b] = b"b"
    mix_a = shell.add_mix(
        title="A",
        url=url_a,
        duration_seconds=60,
        platform=Platform.SOUNDCLOUD,
        platform_id="pl-a",
        artist_name="DJ Example",
    )
    mix_b = shell.add_mix(
        title="B",
        url=url_b,
        duration_seconds=60,
        platform=Platform.SOUNDCLOUD,
        platform_id="pl-b",
        artist_name="DJ Example",
    )
    shell.rate_mix(mix_a.id, Stars.FIVE)
    shell.rate_mix(mix_b.id, Stars.FIVE)
    intent = shell.create_intent(
        "Play",
        seed=4,
        device_hours=[(shell.device_id, 7200)],
    )
    shell.fill_caches()
    shell.begin_transport(intent.id, mix_a.id)
    shell.skip(intent.id)

    payload = shell.playlog(intent.id)
    rows = {str(r["id"]): r for r in payload["items"]}
    assert rows[str(mix_a.id)]["retained_previous"] is True


def test_skip_produces_skipped_after_delay(tmp_path: Path) -> None:
    source = FakeSource()
    clk = FakeClock()
    shell = _shell(tmp_path, source, clock=clk)
    url_a = "https://example.com/skip-a"
    url_b = "https://example.com/skip-b"
    source.bytes_by_url[url_a] = b"a"
    source.bytes_by_url[url_b] = b"b"
    mix_a = shell.add_mix(
        title="A",
        url=url_a,
        duration_seconds=60,
        platform=Platform.SOUNDCLOUD,
        platform_id="skip-a",
        artist_name="DJ Example",
    )
    mix_b = shell.add_mix(
        title="B",
        url=url_b,
        duration_seconds=60,
        platform=Platform.SOUNDCLOUD,
        platform_id="skip-b",
        artist_name="DJ Example",
    )
    shell.rate_mix(mix_a.id, Stars.FIVE)
    shell.rate_mix(mix_b.id, Stars.FIVE)
    intent = shell.create_intent(
        "Play",
        seed=2,
        device_hours=[(shell.device_id, 7200)],
    )
    shell.fill_caches()
    shell.begin_transport(intent.id, mix_a.id)
    shell.skip(intent.id)

    clk.advance(5 * 60 + 1)
    shell.commit_pending_skips()

    assert shell.catalog.mixes[mix_a.id].skipped
    assert any(e.type is EventType.SKIPPED for e in shell.export_events())