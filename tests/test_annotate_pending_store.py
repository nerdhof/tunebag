"""Issue 04 (view-snapshot-store): annotate pending via ViewSnapshotStore."""

from __future__ import annotations

from pathlib import Path


def _static() -> tuple[str, str]:
    root = Path(__file__).resolve().parents[1] / "src" / "tunebag" / "static"
    return (root / "app.js").read_text(), (root / "index.html").read_text()


def _js_function_body(js: str, signature: str) -> str:
    """Approximate source from `signature` through the next top-level async/function."""
    start = js.index(signature)
    rest = js[start + len(signature) :]
    next_fn = len(rest)
    for marker in ("\nasync function ", "\nfunction "):
        idx = rest.find(marker)
        if idx != -1:
            next_fn = min(next_fn, idx)
    return rest[:next_fn]


def test_annotate_pending_uses_view_snapshot_store_not_parallel_sets() -> None:
    """Rate/Reject/Un-reject pending lives on the store; no parallel Sets."""
    js, html = _static()
    assert "/static/app.js?v=118" in html
    assert "pendingRejects" not in js
    assert "pendingUnrejects" not in js
    assert "function setAnnotatePending(" in js
    assert "function dropAnnotatePending(" in js
    assert 'ANNOTATE_PENDING_SECTIONS = ["mixes", "playlog", "player"]' in js
    set_body = _js_function_body(js, "function setAnnotatePending")
    drop_body = _js_function_body(js, "function dropAnnotatePending")
    assert "viewSnapshotStore.setPending" in set_body
    assert "viewSnapshotStore.dropPending" in drop_body
    assert "ANNOTATE_PENDING_SECTIONS" in set_body
    assert "ANNOTATE_PENDING_SECTIONS" in drop_body


def test_annotate_kits_set_and_drop_pending_around_writes() -> None:
    """Kits set pending before write; drop on failure; success awaits hard refresh."""
    js, _html = _static()
    row = _js_function_body(js, "function mountRowAnnotateKit")
    player = _js_function_body(js, "function mountPlayerAnnotateKit")
    rate_player = _js_function_body(js, "async function rateCurrentPlayerMix")

    assert 'setAnnotatePending(mix.id, "rate"' in row
    assert 'setAnnotatePending(mix.id, "reject"' in row
    assert 'setAnnotatePending(mix.id, "unreject"' in row
    assert 'dropAnnotatePending(mix.id, "rate"' in row
    assert 'dropAnnotatePending(mix.id, "reject"' in row
    assert 'dropAnnotatePending(mix.id, "unreject"' in row
    assert "await refreshAfterAnnotateMutation" in row
    assert ".finally(" not in row

    assert 'setAnnotatePending(mixId, "reject"' in player
    assert 'dropAnnotatePending(mixId, "reject"' in player
    assert "await refreshAfterAnnotateMutation" in player

    assert 'setAnnotatePending(mixId, "rate"' in rate_player
    assert 'dropAnnotatePending(mixId, "rate"' in rate_player
    assert "await refreshAfterAnnotateMutation" in rate_player


def test_mixes_playlog_player_apply_section_clears_pending() -> None:
    """Confirmed snapshot apply for annotate sections goes through the store."""
    js, _html = _static()
    mixes = _js_function_body(js, "async function refreshMixesNow")
    playlog = _js_function_body(js, "async function refreshPlaylogNow")
    player = _js_function_body(js, "async function refreshPlayerNow")
    assert 'viewSnapshotStore.applySection("mixes"' in mixes
    assert 'viewSnapshotStore.applySection("playlog"' in playlog
    assert 'viewSnapshotStore.applySection("player"' in player
