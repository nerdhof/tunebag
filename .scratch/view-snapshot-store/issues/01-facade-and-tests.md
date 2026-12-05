# 01: ViewSnapshotStore facade + facade tests

**What to build:** The companion gains a public ViewSnapshotStore facade (soft/hard refresh intake, confirmed section replace, section patch, pending overlay keyed by `(section, entityId, verb)`, subscribe by section and optional entity key). Facade unit tests prove pending isolation, clear-on-section-apply, write-failure drop, soft vs hard signaling, and patch vs replace — without a browser and without requiring live UI wiring yet.

**Blocked by:** None (can start immediately).

**Status:** ready-for-agent

- [x] Public facade is the only intended companion subscribe/reconcile interface; pending/fetch helpers are not separate public seams
- [x] Facade tests cover pending key isolation, clear when confirmed section snapshot applies, failure drops pending, soft vs hard intake, section replace and section patch
- [x] Live companion freshness may still use today’s refresh path; this ticket does not require all-sections cutover

## Comments

- Implemented: `createViewSnapshotStore` in `src/tunebag/static/view_snapshot_store.js` (internals `view_snapshot_pending.js`, `view_snapshot_fetch.js`). Facade tests via `tests/js/view_snapshot_store.test.mjs` + pytest wrapper `tests/test_view_snapshot_store_facade.py`. No `app.js` wiring yet (tickets 02+).
