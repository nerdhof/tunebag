# 06: Section patch — Cache progress → Playlog cells

**What to build:** Throttled origin Cache progress updates confirmed companion state via ViewSnapshotStore section patch (merge into confirmed snapshots) so Playlog/Cache cells update without a full Playlog remount every progress tick. Patch and full section replace share one confirmed-state owner.

**Blocked by:** 02: Soft path — all view-notice sections through the store

**Status:** ready-for-human

- [x] Cache progress applies through store section patch, not a forever bypass beside the hub
- [x] Progress ticks do not force full Playlog remount each time
- [x] Download start/end (or other existing full remount cases) still use section replace / hard-or-soft refresh as appropriate
- [x] Facade or contract coverage asserts patch vs replace behavior for this path

## Comments

- Wired in `refreshFilesNow`: soft CACHE-only with active `downloads` → `patchSection("cache")`; force or `sectionReplace` (playlog also in batch = download start/end) → `applySection`. Paint + `patchPlaylogCacheFromFiles` from `getView("cache")`. Contracts in `test_cache_push_notices.py` / `test_sse_ui_refetch.py`; `app.js?v=113`.
