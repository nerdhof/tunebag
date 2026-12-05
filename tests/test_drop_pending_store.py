"""Issue 05 (view-snapshot-store): Drop pending via ViewSnapshotStore."""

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


def test_drop_pending_uses_view_snapshot_store_not_parallel_set() -> None:
    """Drop pending lives on the store; no parallel Drop-only Set."""
    js, html = _static()
    assert "/static/app.js?v=117" in html
    assert "pendingSequenceDrops" not in js
    assert "function setDropPending(" in js
    assert "function dropDropPending(" in js
    assert 'DROP_PENDING_SECTIONS = ["playlog", "intents", "cache"]' in js
    set_body = _js_function_body(js, "function setDropPending")
    drop_body = _js_function_body(js, "function dropDropPending")
    assert "viewSnapshotStore.setPending" in set_body
    assert "viewSnapshotStore.dropPending" in drop_body
    assert "DROP_PENDING_SECTIONS" in set_body
    assert "DROP_PENDING_SECTIONS" in drop_body
    assert '"drop"' in set_body
    assert '"drop"' in drop_body


def test_confirm_drop_sets_and_drops_pending_around_write() -> None:
    """Confirm sets pending before write; drop on failure; success awaits hard refresh."""
    js, _html = _static()
    body = _js_function_body(js, "async function confirmDropFromSequence")
    assert "setDropPending(" in body
    assert "dropDropPending(" in body
    assert "await refreshViewSectionsHard" in body
    # Success clears via applySection on hard refresh — no parallel Set delete.
    assert "pendingSequenceDrops" not in body
    # Failure path must drop pending (set before try; drop in catch).
    try_idx = body.index("try {")
    catch_idx = body.index("} catch")
    before_try = body[:try_idx]
    success = body[try_idx:catch_idx]
    failure = body[catch_idx:]
    assert "setDropPending(" in before_try
    assert "dropDropPending(" in failure
    assert "await dropFromSequence" in success
    assert "await refreshViewSectionsHard" in success
    assert "dropDropPending(" not in success
    assert "setDropPending(" not in success


def test_playlog_intents_cache_apply_section_clears_drop_pending() -> None:
    """Confirmed snapshot apply for Drop sections goes through the store."""
    js, _html = _static()
    playlog = _js_function_body(js, "async function refreshPlaylogNow")
    intents = _js_function_body(js, "async function refreshIntentsNow")
    files = _js_function_body(js, "async function refreshFilesNow")
    assert 'viewSnapshotStore.applySection("playlog"' in playlog
    assert 'viewSnapshotStore.applySection("intents"' in intents
    assert 'viewSnapshotStore.applySection("cache"' in files
