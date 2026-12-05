# 07: Contract — remove shallow refresh ownership + retarget remaining scans

**What to build:** The companion no longer has two refresh architectures. Shallow central refresh-as-owner is removed or reduced to a thin delegate into ViewSnapshotStore. Remaining static JS contract tests assert store-mediated soft/hard/pending/patch wiring. Landing stays green with all sections on the store.

**Blocked by:** 03: Hard path — mutation refresh through the store; 04: Pending overlay — Rate / Reject / Un-reject; 05: Pending overlay — Drop (+ remaining sequence mutation greys); 06: Section patch — Cache progress → Playlog cells

**Status:** ready-for-human

- [x] No dual user-facing refresh architecture remains for view sections
- [x] Contract string scans retargeted off legacy-only refresh ownership where they asserted the old path
- [x] Soft notice, hard mutation, pending annotate/Drop, and Cache patch paths all verified green together
- [x] Device ViewNoticeBus / SSE behavior unchanged except any naming required by companion wiring tests

## Comments

- Routed leftover mutation/soft `refreshX` sites through `refreshViewSectionsHard` / soft store intake; UI chrome `force: true` stays direct paint. Bootstrap binds store then `await refreshAllViewSurfaces()`. `applySection` for activity/peers/pairing_session. Soft helpers await flush. Contracts retargeted to `*Now` bodies / current HTML / store hard for Add assignment; SSE mixes-notice filter; unreject-bytes aligned with sibling fill semantics. Cache-bust `app.js?v=116`. UI-ACTIONS.md deferred to issue 08. Pre-existing Device reds (`test_last_heard_rising_edge_*`, `test_peer_last_heard_ingest_*`, `test_unreject_during_soft_keeps_file_bytes`) left alone.
