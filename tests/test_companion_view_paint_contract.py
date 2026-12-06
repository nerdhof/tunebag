"""Issue 03 (companion-paint-seam): view-driven paint + no dual pending chrome.

Static companion contracts lock the closed paint seam: surfaces subscribe to
`view` for paint, refresh-only subscribe is not the sole binding, and
mark/reconcile dual pending chrome helpers cannot return. Soft/hard refresh
intake remains asserted in test_view_notice_refresh_contract.py.
"""

from __future__ import annotations

from pathlib import Path

VIEW_NOTICE_SECTIONS = (
    "mixes",
    "playlog",
    "intents",
    "peers",
    "cache",
    "activity",
    "pairing_session",
    "player",
)

# refresh*Now (or peers/pairing_session refresh) that apply/patch into the store.
SECTION_REFRESH = {
    "mixes": "async function refreshMixesNow",
    "playlog": "async function refreshPlaylogNow",
    "intents": "async function refreshIntentsNow",
    "peers": "async function refreshPeers",
    "cache": "async function refreshFilesNow",
    "activity": "async function refreshActivityNow",
    "pairing_session": "async function refreshPairingSession",
    "player": "async function refreshPlayerNow",
}

SECTION_PAINT = {
    "mixes": "function paintMixes(view",
    "playlog": "function paintPlaylog(view",
    "intents": "function paintIntents(view",
    "peers": "function paintPeers(view",
    "cache": "function paintCache(view",
    "activity": "function paintActivity(view",
    "pairing_session": "function paintPairingSession(view",
    "player": "function paintPlayer(view",
}

# Deleted dual pending chrome — must not return under any name.
FORBIDDEN_DUAL_PENDING_HELPERS = (
    "markRejectPending",
    "clearRejectPending",
    "markUnrejectPending",
    "clearUnrejectPending",
    "reconcileAnnotatePendingChrome",
    "reconcileSequenceDropPendingChrome",
)


def _static_js() -> str:
    root = Path(__file__).resolve().parents[1] / "src" / "tunebag" / "static"
    return (root / "app.js").read_text()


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


def test_bind_requires_view_subscribe_and_paint_for_all_sections() -> None:
    """Every view-notice section paints from view events via bind + paint*."""
    js = _static_js()
    assert "function bindViewSnapshotStoreSurfaces" in js
    bind = _js_function_body(js, "function bindViewSnapshotStoreSurfaces")
    assert "VIEW_NOTICE_SECTIONS" in bind
    assert "viewSnapshotStore.subscribe" in bind
    assert "paintViewSection" in bind
    assert "viewPaintMode" in bind
    assert "event.view" in bind
    assert "bindViewSnapshotStoreSurfaces()" in js

    paint_dispatch = _js_function_body(js, "function paintViewSection")
    for section in VIEW_NOTICE_SECTIONS:
        assert SECTION_PAINT[section] in js, f"missing paint for {section}"
        assert f'case "{section}"' in paint_dispatch or f"case '{section}'" in paint_dispatch


def test_bind_forbids_refresh_only_as_sole_surface_binding() -> None:
    """Subscribe must handle refresh (fetch) and view (paint), not refresh alone."""
    js = _static_js()
    bind = _js_function_body(js, "function bindViewSnapshotStoreSurfaces")
    assert 'event.type === "refresh"' in bind or "event.type === 'refresh'" in bind
    assert "enqueueStoreSurfaceRefresh" in bind or "refreshAffectedSurfaces" in bind
    # Affirmative view→paint path (not refresh-only subscribe).
    assert "paintViewSection(section, event.view" in bind
    assert "viewPaintMode(event.cause" in bind


def test_refresh_now_paths_are_fetch_apply_only() -> None:
    """Section refresh handlers fetch + apply/patch; they do not paint DOM."""
    js = _static_js()
    paint_names = tuple(
        sig.split("(")[0].removeprefix("function ") for sig in SECTION_PAINT.values()
    ) + ("paintViewSection",)
    for section in VIEW_NOTICE_SECTIONS:
        body = _js_function_body(js, SECTION_REFRESH[section])
        assert (
            "viewSnapshotStore.applySection" in body
            or "viewSnapshotStore.patchSection" in body
        ), f"{section} refresh must apply/patch via store"
        for paint in paint_names:
            assert paint not in body, f"{section} refresh must not call {paint}"
        # No surface-root DOM remount inside the fetch path.
        assert "innerHTML" not in body, f"{section} refresh must not set innerHTML"
        assert "replaceChildren" not in body, (
            f"{section} refresh must not replaceChildren"
        )


def test_forbids_mark_reconcile_dual_pending_chrome_helpers() -> None:
    """Deleted mark/reconcile pending helpers must not reappear."""
    js = _static_js()
    for name in FORBIDDEN_DUAL_PENDING_HELPERS:
        assert f"function {name}" not in js, f"dual pending helper {name} must stay deleted"
        assert f"{name}(" not in js, f"dual pending helper call {name}( must stay deleted"
