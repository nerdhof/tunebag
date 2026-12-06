# 03: Replace-don’t-layer cleanup

**What to build:** Ceremony and Drop/Queue behavior are maintained at the SequenceCommitter seam only. Catalog maintenance (and any leftover) tests bind to SequenceCommitter-shaped ports. DeviceAgent private `_rebuild_*` / `_fillup_*` pass-throughs are gone. Tests that only poked those privates are deleted. CI does not double-maintain the same wiring on agent internals and SequenceCommitter.

**Blocked by:** 02 (Drop + Queue on SequenceCommitter).

**Status:** ready-for-agent

- [ ] No DeviceAgent private rebuild/fillup pass-throughs remain for Sequence ceremony
- [ ] Maintenance / sequence tests that faked agent privates are retargeted onto SequenceCommitter ports (or deleted if redundant)
- [ ] Drop/Queue and spine module tests remain the primary ceremony coverage; agent/HTTP suites stay slim routing proof
- [ ] Full relevant suite green with a single ownership story for the commit spine
