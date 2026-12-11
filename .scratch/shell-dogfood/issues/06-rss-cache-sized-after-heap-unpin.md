# 06: Shell RSS still Cache-sized after heap-unpin

**What to build:** Confirm whether ~68GB Shell RSS after [05](05-release-cache-memory-pin.md) is a stale process (pre-fix embed) or a second pin; fix only if post-restart RSS still tracks `~/.tunebag/*/blobs`.

**Blocked by:** —

**Status:** resolved

- [x] Confirm Shell was fully quit/relaunched **after** `203f5c2` (fix landed 2026-12-08 09:21; Debug Tunebag.app binary mtime was 09:08 — embed imports Python once, no hot reload)
- [x] Measured loop: `scripts/rss_spike_repro.py` against `~/.tunebag/laptop` (blobs ≈ 51G)
- [x] HITL watch: `scripts/watch_tunebag_rss.sh` + `TUNEBAG_DEBUG_BLOB_READS=1` for Shell dogfood
- [x] Cap concurrent peer File copies (`PEER_COPIES=2`) — unbounded fill pool held full Mix bodies in heap

## Acceptance

Steady-state Shell RSS does not track total blob Cache size after a clean launch on code that includes the 05 unpin. Transient spikes of **one** Mix/Album during fill are OK; multi-tens-of-GB steady state is not. Peer catch-up fill keeps ≤ `PEER_COPIES` in-flight full bodies.

## Answer

**Measured (2026-12-08):**

| Step | Result |
|------|--------|
| Boot / `cache_snapshot` / `files()` | GREEN — ~100–200 MiB, **0** blob `read_bytes` |
| `refresh_intent_folders` | GREEN — hardlinks work (11664 intent files), **0** blob reads |
| Unbounded parallel `ensure_complete` × 18 × 256 MiB peer bodies | RED — `live_bytes=4.50 GiB` (product held full peer Mix bodies; macOS `ps` RSS under-reported) |
| CacheFill peer pool after fix | GREEN — `peak_peer_copies ≤ PEER_COPIES` (2) |

**Falsified:** intent-folder copy fallback loading Cache into heap on this bag.

**Confirmed:** Cache fill submitted unlimited peer copies on the 18-worker pool while `HttpPeerBytes` / `ensure_complete` keep whole Mix/Album bodies in RAM → sudden multi-GiB spikes on peer catch-up / Fill. Not the old `_memory` pin; a second path.

**Fix:** `PEER_COPIES = 2` semaphore in [`cache_fill.py`](../../../src/tunebag/cache_fill.py) (same shape as origin per-platform slots). Regression: `test_peer_pool_caps_concurrent_copies`. Streaming peer GET to disk remains follow-up debt.

**HITL:** launch Shell with `TUNEBAG_DEBUG_BLOB_READS=1`, run `scripts/watch_tunebag_rss.sh`; on SPIKE check dump + stderr blob-read stacks.

## Notes (2026-12-08)

Dogfood report: mem footprint **68GB again**. Disk Cache: `~/.tunebag/laptop/blobs` ≈ **51G** (+543M covers). Issue 05 removed `ReleaseCache._memory`. Harness logs under `.scratch/shell-dogfood/rss-spike-harness-*.txt`.
