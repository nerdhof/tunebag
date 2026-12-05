# 06: Section patch — Cache progress → Playlog cells

**What to build:** Throttled origin Cache progress updates confirmed companion state via ViewSnapshotStore section patch (merge into confirmed snapshots) so Playlog/Cache cells update without a full Playlog remount every progress tick. Patch and full section replace share one confirmed-state owner.

**Blocked by:** 02: Soft path — all view-notice sections through the store

**Status:** ready-for-agent

- [ ] Cache progress applies through store section patch, not a forever bypass beside the hub
- [ ] Progress ticks do not force full Playlog remount each time
- [ ] Download start/end (or other existing full remount cases) still use section replace / hard-or-soft refresh as appropriate
- [ ] Facade or contract coverage asserts patch vs replace behavior for this path
