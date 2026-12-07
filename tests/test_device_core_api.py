"""Device core API façade: playable paths, signals, origin_fetch capability."""

from __future__ import annotations

from datetime import datetime, timedelta
from pathlib import Path

from tunebag.device_core_api import DeviceCoreApi, PlayableNotReady, PlayablePath
from tunebag.domain import Platform, ReleaseKind, Stars
from tunebag.events import EventType
from tunebag.source import ArtistListing, FakeSource, Track, Upload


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


def test_player_state_prefers_first_local_when_assignment_head_missing(
    tmp_path: Path,
) -> None:
    """Idle Play chrome must not pin to a cache-miss assignment head."""
    source = FakeSource()
    shell = _shell(tmp_path, source)
    head_url = "https://example.com/head-missing"
    local_url = "https://example.com/second-local"
    source.bytes_by_url[head_url] = b"audio:missing"
    source.bytes_by_url[local_url] = b"audio:local"
    head = shell.add_mix(
        title="Head Missing",
        url=head_url,
        duration_seconds=60,
        platform=Platform.SOUNDCLOUD,
        platform_id="head-missing",
        artist_name="DJ Example",
    )
    local = shell.add_mix(
        title="Local Second",
        url=local_url,
        duration_seconds=60,
        platform=Platform.SOUNDCLOUD,
        platform_id="second-local",
        artist_name="DJ Example",
    )
    shell.rate_mix(head.id, Stars.FIVE)
    shell.rate_mix(local.id, Stars.FIVE)
    intent = shell.create_intent(
        "Play",
        seed=1,
        device_hours=[(shell.device_id, 7200)],
    )
    shell.fill_caches()
    assert shell._agent._has_local_file(head.id)
    assert shell._agent._has_local_file(local.id)
    # Drop head blob so assignment head is a cache miss; keep second local.
    assert shell._agent._cache.remove(head.id)

    state = shell.player_state(intent.id)

    assert state["current_mix_id"] == str(local.id)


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


def _two_local_mixes(
    shell: DeviceCoreApi, source: FakeSource, tag: str
) -> tuple[object, object, object]:
    urls = [f"https://example.com/{tag}-a", f"https://example.com/{tag}-b"]
    mixes = []
    for index, url in enumerate(urls):
        source.bytes_by_url[url] = b"audio"
        mix = shell.add_mix(
            title="AB"[index],
            url=url,
            duration_seconds=60,
            platform=Platform.SOUNDCLOUD,
            platform_id=f"{tag}-{index}",
            artist_name="DJ Example",
        )
        shell.rate_mix(mix.id, Stars.FIVE)
        mixes.append(mix)
    intent = shell.create_intent(
        "Play",
        seed=3,
        device_hours=[(shell.device_id, 7200)],
    )
    shell.fill_caches()
    return mixes[0], mixes[1], intent


def test_mark_played_and_continue_stays_shell_playback(tmp_path: Path) -> None:
    """Shell Mark played = Last heard + Played + next, decode stays in Shell."""
    source = FakeSource()
    shell = _shell(tmp_path, source)
    mix_a, mix_b, intent = _two_local_mixes(shell, source, "mp")
    shell.begin_transport(intent.id, mix_a.id)
    shell.report_playhead(20.0)

    next_mix = shell.mark_played_and_continue(intent.id)

    assert shell._agent._shell_playback is True
    assert next_mix.id == mix_b.id
    assert shell._agent._current_mix_id == mix_b.id
    assert shell.catalog.mixes[mix_a.id].played
    assert not shell.catalog.mixes[mix_a.id].skipped
    types = [e.type for e in shell.export_events()]
    assert EventType.LAST_HEARD in types
    assert EventType.PLAYED in types
    assert EventType.SKIPPED not in types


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
    result = shell.report_release_end()

    assert result["outcome"] == "release_continue"
    assert result["mix_id"] == str(mix_b.id)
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


def _shell_album_source() -> FakeSource:
    """Three tracks totaling 1800s so default min_duration (600) accepts the album."""
    source = FakeSource()
    track_urls = (
        "https://artist.bandcamp.com/track/one",
        "https://artist.bandcamp.com/track/two",
        "https://artist.bandcamp.com/track/three",
    )
    source.add_listing(
        "https://artist.bandcamp.com/music",
        ArtistListing(
            platform=Platform.BANDCAMP,
            platform_id="artist",
            name="Artist",
            url="https://artist.bandcamp.com/music",
            uploads=[
                Upload(
                    platform=Platform.BANDCAMP,
                    platform_id="album-shell",
                    title="Shell Album",
                    url="https://artist.bandcamp.com/album/shell",
                    duration_seconds=0,
                    tracks=(
                        Track(
                            platform_id="t1",
                            title="One",
                            url=track_urls[0],
                            duration_seconds=600,
                            size_bytes=1_000_000,
                        ),
                        Track(
                            platform_id="t2",
                            title="Two",
                            url=track_urls[1],
                            duration_seconds=900,
                            size_bytes=2_000_000,
                        ),
                        Track(
                            platform_id="t3",
                            title="Three",
                            url=track_urls[2],
                            duration_seconds=300,
                            size_bytes=500_000,
                        ),
                    ),
                ),
            ],
        ),
    )
    for url in track_urls:
        source.bytes_by_url[url] = f"audio:{url}".encode()
    return source


def _add_shell_album(shell: DeviceCoreApi, source: FakeSource):
    result = shell.add_artists(["https://artist.bandcamp.com/music"])
    assert result["added"] == 1
    albums = [
        m for m in shell.catalog.mixes.values() if m.kind is ReleaseKind.ALBUM
    ]
    assert len(albums) == 1
    album = albums[0]
    shell.rate_mix(album.id, Stars.FIVE)
    intent = shell.create_intent(
        "Album",
        seed=1,
        device_hours=[(shell.device_id, 3600)],
    )
    shell.fill_caches()
    return album, intent


def test_shell_playable_path_album_maps_timeline_and_base(tmp_path: Path) -> None:
    source = _shell_album_source()
    shell = _shell(tmp_path, source)
    album, intent = _add_shell_album(shell, source)

    # Track durations 600+900+300; timeline 650 → track 2 @ 50s, base 600.
    result = shell.playable_path(intent.id, album.id, timeline_seconds=650.0)

    assert isinstance(result, PlayablePath)
    assert result.path.is_file()
    assert result.start_seconds == 50.0
    assert result.timeline_base_seconds == 600.0


def test_shell_report_playhead_syncs_album_index(tmp_path: Path) -> None:
    """Shell playhead into track 2 timeline updates album_index (and can pull back)."""
    source = _shell_album_source()
    shell = _shell(tmp_path, source)
    album, intent = _add_shell_album(shell, source)
    shell.begin_transport(intent.id, album.id)
    assert shell._agent._playback.album_index == 0

    # Mid track 2 (600+50); seek-equivalent timeline via playhead after arm.
    shell._agent._playback.album_index = 1
    shell.report_playhead(650.0)
    assert shell._agent._playback.album_index == 1

    # Stale ahead index with early playhead must pull back (partial advance).
    shell._agent._playback.album_index = 2
    shell.report_playhead(100.0)
    assert shell._agent._playback.album_index == 0

    # Exact track-1 boundary must not jump forward (natural-end playhead).
    shell._agent._playback.album_index = 0
    shell.report_playhead(600.0)
    assert shell._agent._playback.album_index == 0


def test_shell_release_end_advances_album_track(tmp_path: Path) -> None:
    source = _shell_album_source()
    shell = _shell(tmp_path, source)
    album, intent = _add_shell_album(shell, source)
    shell.begin_transport(intent.id, album.id)
    shell.report_playhead(600.0)

    result = shell.report_release_end()

    assert result["outcome"] == "track_advance"
    assert result["mix_id"] == str(album.id)
    assert result["position_seconds"] == 600.0
    assert shell.catalog.playheads[album.id].position_seconds == 600.0
    assert shell.catalog.mixes[album.id].played is False
    state = shell.player_state(intent.id)
    assert state["playing"] is True
    assert state["album_index"] == 1
    assert state["current_mix_id"] == str(album.id)
    assert state["played"] is False
    types = {e.type for e in shell.export_events()}
    assert EventType.PLAYHEAD in types
    assert EventType.PLAYED not in types


def test_shell_release_end_after_pause_still_advances(tmp_path: Path) -> None:
    """Shell natural-end must advance even when pause cleared playing."""
    source = _shell_album_source()
    shell = _shell(tmp_path, source)
    album, intent = _add_shell_album(shell, source)
    shell.begin_transport(intent.id, album.id)
    assert shell._agent._playback.album_index == 0
    shell.report_playhead(600.0)
    shell.pause(600.0)
    assert shell._agent._playback.playing is False
    assert shell._agent._playback.album_index == 0

    result = shell.report_release_end()

    assert result["outcome"] == "track_advance"
    assert result["mix_id"] == str(album.id)
    assert result["position_seconds"] == 600.0
    state = shell.player_state(intent.id)
    assert state["playing"] is True
    assert state["album_index"] == 1
    assert shell.catalog.mixes[album.id].played is False


def test_shell_release_end_recovers_null_album_index(tmp_path: Path) -> None:
    """Missing album_index still advances from playhead (not MarkPlayed)."""
    source = _shell_album_source()
    shell = _shell(tmp_path, source)
    album, intent = _add_shell_album(shell, source)
    shell.begin_transport(intent.id, album.id)
    shell.report_playhead(600.0)
    shell._agent._playback.album_index = None

    result = shell.report_release_end()

    assert result["outcome"] == "track_advance"
    state = shell.player_state(intent.id)
    assert state["album_index"] == 1
    assert shell.catalog.mixes[album.id].played is False


def test_shell_release_end_last_album_track_marks_played(tmp_path: Path) -> None:
    source = _shell_album_source()
    shell = _shell(tmp_path, source)
    album, intent = _add_shell_album(shell, source)
    shell.begin_transport(intent.id, album.id)
    # Arm at last track (600+900=1500 timeline).
    shell.seek(1500.0)
    shell.report_playhead(1800.0)

    result = shell.report_release_end()

    assert result["outcome"] == "idle"
    assert shell.catalog.mixes[album.id].played is True
    assert shell.catalog.playheads[album.id].position_seconds == 1800.0
    state = shell.player_state(intent.id)
    assert state["playing"] is False
    assert state["played"] is True
    types = {e.type for e in shell.export_events()}
    assert EventType.PLAYED in types