"""Cache fill owns request_fill single-flight and override coalesce."""

from __future__ import annotations

from cache_fill_fakes import ports_with_one_gap

from tunebag.cache_fill import CacheFill


def test_request_fill_coalesces_while_in_progress() -> None:
    ports, _intent_id = ports_with_one_gap()
    fill = CacheFill(ports)

    assert fill.request_fill() is True
    assert ports.entered_ensure is not None
    assert ports.entered_ensure.wait(timeout=5.0)
    assert fill.fill_in_progress is True
    assert fill.request_fill() is False
    assert fill.fill_in_progress is True

    assert ports.gate is not None
    ports.gate.set()
    fill.wait_for_fill(timeout=5.0)
    assert fill.fill_in_progress is False
    assert ports.ensure_calls
    assert ports.ensure_calls[0] in ports.local_files
    assert len(ports.ensure_calls) == 1


def test_request_fill_fill_all_supersedes_pending_fill_now() -> None:
    ports, intent_id = ports_with_one_gap()
    fill = CacheFill(ports)

    assert fill.request_fill() is True
    assert ports.entered_ensure is not None
    assert ports.entered_ensure.wait(timeout=5.0)
    assert fill.request_fill(override_intent_id=intent_id) is False
    assert fill.request_fill(override_all_intents=True) is False

    assert ports.gate is not None
    ports.gate.set()
    fill.wait_for_fill(timeout=5.0)
    assert fill.fill_in_progress is False
    # First pass fills the gap; coalesced follow-up runs as Fill all (not fill-now).
    assert ports.ensure_calls[0] in ports.local_files
    assert any("fill-all" in note for note in ports.notes)
    assert not any("fill-now" in note for note in ports.notes)
