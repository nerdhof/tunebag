"""Rate/tag submit must not hang the companion via Activity SSE storms."""

from __future__ import annotations

import logging
import threading
import time
from pathlib import Path

from tunebag.agent import DeviceAgent
from tunebag.domain import Platform, Stars
from tunebag.player import NullPlayer
from tunebag.source import FakeSource
from tunebag.ui_notices import UIViewSection


def _agent(tmp_path: Path, name: str = "laptop") -> tuple[DeviceAgent, FakeSource]:
    source = FakeSource()
    agent = DeviceAgent(
        name,
        priority=1,
        source=source,
        data_dir=tmp_path / name,
        player=NullPlayer(),
    )
    return agent, source


def _add_mix(agent: DeviceAgent, source: FakeSource) -> object:
    url = "https://example.com/hang-annotate"
    source.bytes_by_url[url] = b"audio:hang"
    return agent.add_mix(
        title="Hang annotate",
        url=url,
        duration_seconds=3600,
        platform=Platform.SOUNDCLOUD,
        platform_id="hang-annotate",
        artist_name="DJ Example",
    )


def test_debug_note_does_not_mark_activity(tmp_path: Path) -> None:
    agent, _source = _agent(tmp_path)
    agent.drain_view_notices()

    agent.note("debug only", level=logging.DEBUG)

    sections = [n.section for n in agent.drain_view_notices()]
    assert UIViewSection.ACTIVITY not in sections
    assert any(e.message == "debug only" for e in agent.activity())


def test_info_note_marks_activity(tmp_path: Path) -> None:
    agent, _source = _agent(tmp_path)
    agent.drain_view_notices()

    agent.note("visible progress")

    assert [n.section for n in agent.drain_view_notices()] == [
        UIViewSection.ACTIVITY
    ]


def test_rate_with_unreachable_http_peer_does_not_flood_activity(
    tmp_path: Path,
) -> None:
    """Unreachable peer Locators used to emit many ACTIVITY notices per rate.

    Live hang: each note (sync start/end, meet failed, nudge failed, DEBUG
    timings) flushed its own SSE activity event; the companion refetch storm
    froze the UI after ★ / tag submit.
    """
    laptop, source = _agent(tmp_path, "laptop")
    phone, _ = _agent(tmp_path, "phone")
    laptop.connect(phone)
    phone.pair(laptop.pairing_payload())
    laptop.wait_for_sync()
    phone.wait_for_sync()
    # Prefer the dead HTTP Locator over in-proc meet (matches live 8778 down).
    laptop.disconnect(phone)
    laptop.remember_peer_url(phone.device_id, "https://127.0.0.1:9")

    mix = _add_mix(laptop, source)
    laptop.wait_for_sync(timeout=5.0)
    laptop.drain_view_notices()

    seen: list[UIViewSection] = []
    lock = threading.Lock()

    def on_notice(notice) -> None:
        with lock:
            seen.append(notice.section)

    unsub = laptop.subscribe_view_notices(on_notice)
    try:
        laptop.rate_mix(mix.id, Stars.FOUR)
        laptop.wait_for_sync(timeout=5.0)
        # Nudge thread may finish slightly after sync.
        deadline = time.monotonic() + 1.0
        while time.monotonic() < deadline:
            time.sleep(0.05)
    finally:
        unsub()

    with lock:
        activity_n = seen.count(UIViewSection.ACTIVITY)
        mixes_n = seen.count(UIViewSection.MIXES)
        playlog_n = seen.count(UIViewSection.PLAYLOG)

    assert mixes_n == 1
    assert playlog_n == 1
    # One sync batch + at most one nudge-pass batch — not one notice per note.
    assert activity_n <= 2, f"activity notices flooded: {activity_n} in {seen}"


def test_tag_with_unreachable_http_peer_does_not_flood_activity(
    tmp_path: Path,
) -> None:
    laptop, source = _agent(tmp_path, "laptop")
    phone, _ = _agent(tmp_path, "phone")
    laptop.connect(phone)
    phone.pair(laptop.pairing_payload())
    laptop.wait_for_sync()
    phone.wait_for_sync()
    laptop.disconnect(phone)
    laptop.remember_peer_url(phone.device_id, "https://127.0.0.1:9")

    mix = _add_mix(laptop, source)
    laptop.wait_for_sync(timeout=5.0)
    laptop.drain_view_notices()

    seen: list[UIViewSection] = []
    lock = threading.Lock()

    def on_notice(notice) -> None:
        with lock:
            seen.append(notice.section)

    unsub = laptop.subscribe_view_notices(on_notice)
    try:
        laptop.add_mix_tag(mix.id, "deep")
        laptop.wait_for_sync(timeout=5.0)
        deadline = time.monotonic() + 1.0
        while time.monotonic() < deadline:
            time.sleep(0.05)
    finally:
        unsub()

    with lock:
        activity_n = seen.count(UIViewSection.ACTIVITY)

    assert activity_n <= 2, f"activity notices flooded: {activity_n} in {seen}"


def test_view_notice_batch_is_thread_local() -> None:
    """Background sync must not nest under a live write batch on another thread."""
    from tunebag.ui_notices import ViewNoticeBus, UIViewSection

    bus = ViewNoticeBus()
    bus.begin_batch()
    bus.mark(UIViewSection.MIXES)

    barrier = threading.Barrier(2)
    child_drained: list[UIViewSection] = []

    def child() -> None:
        barrier.wait()
        bus.mark(UIViewSection.ACTIVITY)
        barrier.wait()

    t = threading.Thread(target=child)
    t.start()
    barrier.wait()  # child marks ACTIVITY at depth 0 on its thread → flush
    barrier.wait()
    t.join()
    child_drained = [n.section for n in bus.drain()]
    assert UIViewSection.ACTIVITY in child_drained
    # Parent batch still open — MIXES not flushed yet.
    assert UIViewSection.MIXES not in child_drained
    bus.end_batch()
    assert [n.section for n in bus.drain()] == [UIViewSection.MIXES]


def test_companion_coalesces_activity_mixes_playlog_refreshes() -> None:
    root = Path(__file__).resolve().parents[1] / "src" / "tunebag" / "static"
    js = (root / "app.js").read_text()
    html = (root / "index.html").read_text()

    assert "activityRefreshEpoch" in js
    assert "mixesRefreshEpoch" in js
    assert "playlogRefreshEpoch" in js
    assert "playerRefreshEpoch" in js
    assert "intentsRefreshEpoch" in js
    assert "async function refreshActivityNow" in js
    assert "async function refreshMixesNow" in js
    assert "async function refreshPlaylogNow" in js
    assert "async function refreshPlayerNow" in js
    assert "async function refreshIntentsNow" in js
    assert "/static/app.js?v=110" in html
