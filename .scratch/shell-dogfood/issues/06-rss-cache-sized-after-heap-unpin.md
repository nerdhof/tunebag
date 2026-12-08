# 06: Shell RSS still Cache-sized after heap-unpin

**What to build:** Confirm whether ~68GB Shell RSS after [05](05-release-cache-memory-pin.md) is a stale process (pre-fix embed) or a second pin; fix only if post-restart RSS still tracks `~/.tunebag/*/blobs`.

**Blocked by:** —

**Status:** needs-info

- [ ] Confirm Shell was fully quit/relaunched **after** `203f5c2` (fix landed 2026-12-08 09:21; Debug Tunebag.app binary mtime was 09:08 — embed imports Python once, no hot reload)
- [ ] After restart: Activity Monitor Memory / `ps` RSS vs `du -sh ~/.tunebag/laptop/blobs` (~51G on dogfood machine)
- [ ] If still Cache-sized: capture whether fill / peer meet / Catalog expand was active; then hunt residual whole-blob buffers (origin `fetch_mix` → `bytes`, `HttpPeerBytes.file_bytes` → `response.content`)

## Acceptance

Steady-state Shell RSS does not track total blob Cache size after a clean launch on code that includes the 05 unpin. Transient spikes of **one** Mix/Album during fill are OK; multi-tens-of-GB steady state is not.

## Notes (2026-12-08)

Dogfood report: mem footprint **68GB again**. Disk Cache: `~/.tunebag/laptop/blobs` ≈ **51G** (+543M covers). Issue 05 removed `ReleaseCache._memory` and stopped peer HEAD/GET from re-pinning; that commit is on `integrate/shell-view-hub` HEAD. Tunebag was not running at investigation time. Highest-likelihood explanation without a post-restart measurement: long-lived Shell started before 05 still held the old `_memory` dict.
