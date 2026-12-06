# 03: Replace-don’t-layer cleanup

**What to build:** Ceremony and Drop/Queue behavior are maintained at the SequenceCommitter seam only. Catalog maintenance (and any leftover) tests bind to SequenceCommitter-shaped ports. DeviceAgent private `_rebuild_*` / `_fillup_*` pass-throughs are gone. Tests that only poked those privates are deleted. CI does not double-maintain the same wiring on agent internals and SequenceCommitter.

**Blocked by:** 02 (Drop + Queue on SequenceCommitter).

**Status:** ready-for-human

- [x] No DeviceAgent private rebuild/fillup pass-throughs remain for Sequence ceremony
- [x] Maintenance / sequence tests that faked agent privates are retargeted onto SequenceCommitter ports (or deleted if redundant)
- [x] Drop/Queue and spine module tests remain the primary ceremony coverage; agent/HTTP suites stay slim routing proof
- [x] Full relevant suite green with a single ownership story for the commit spine (pre-existing last_heard notice failures ×2 remain; unrelated)

## Comments

- Implemented: `MaintenanceActions` / BoundMaintenance / `test_catalog_maintenance` use SequenceCommitter-shaped ports (`commit_rebuild_all` / `commit_fillup_all` / `commit_rebuild_unfilled` / `apply_rebuild`). DeviceAgent binds enveloped `commit_*` closures at construction (empty-peek for unfilled stays in the envelope); no `_rebuild_*` / `_fillup_*` methods. Drop/Queue agent ceremony duplicates removed; slim agent facade + HTTP + UI + pure helpers kept. ADR-0009 / CONTEXT envelope wording aligned. Full suite: 611 passed; 2 pre-existing last_heard notice failures unrelated to this cut.
- Review follow-up: restored slim agent Drop/Queue facade routing smokes (US 23); CONTEXT names empty `needs_rebuild` peek as allowed envelope step.
