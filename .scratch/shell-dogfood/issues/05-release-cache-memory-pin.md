# 05: ReleaseCache Mix heap pin (Shell RSS)

**What to build:** Stop Device-core `ReleaseCache` from pinning every Mix blob in the Python heap so Shell RSS does not grow with Cache size (dogfood saw ~75GB).

**Blocked by:** —

**Status:** resolved

- [x] Remove `ReleaseCache._memory`; Mix storage/reads are disk-only
- [x] Peer Mix/Album HEAD probes presence without loading blob/track bodies
- [x] Peer Mix/Album track GET streams via `FileResponse` (no full-body `Response(content=…)`)
- [x] Regression tests: `test_store_mix_and_mix_bytes_do_not_pin_heap`, `test_file_head_does_not_pin_mix_bytes`, `test_album_head_does_not_load_track_bodies`

## Acceptance

After Cache fill and/or peer presence probes, Shell process RSS does not track total Cache byte size (Mixes stay on disk; heap does not retain every blob).

## Answer

Cause: `store_mix` / `mix_bytes` pinned every Mix in `_memory`; peer HEAD called `file_bytes` / `album_track_bytes` and re-pinned. Fix: disk-only Mix path in `release_cache.py`; HEAD uses `_has_local_file` + catalog track count; GET uses `FileResponse` on blob/track paths in `web.py`.
