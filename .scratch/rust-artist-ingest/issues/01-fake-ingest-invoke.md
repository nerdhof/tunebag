# 01: FakeSource + ingest core + invoke

**What to build:** Injectable FakeSource, `artists.rs` add/refresh Event append + maintenance kick, wire `artistsAdd` / `artistsRefresh` in invoke (remove from NOT_IMPLEMENTED).

**Blocked by:** —

**Status:** resolved

- [x] FakeSource `list_uploads` for tests
- [x] `artistsAdd` / `artistsRefresh` return `{ok, added, mixes, artists}`
- [x] Dedupe by `(platform, platform_id)`; skip rejects
- [x] `commit_rebuild_unfilled` + `request_fill` when mixes added

## Comments

