# 02: Offload discovery / headline peer HTTP off the host invoke lane

**What to build:** Ticket `01` showed releasing FFI `SESSION` alone does **not** unblock Play on Android/macOS: every core invoke shares one host thread (`hostExecutor` / `hostQueue`), so Play waits behind `refreshDiscovery` even if SESSION is free. Do **not** split `hostExecutor` (spec out of scope).

Deepen so **`refreshDiscovery` / `follow_discovered`** and **`cacheSupplyHeadline` / `live_peers` meets** run peer HTTP on a **core-owned background path** (not the host invoke thread). The host invoke should return promptly (accepted / cached snapshot / in-flight); completion reports through existing section notices (or the same notice spine sync already uses). Discovery post-ingest must reuse the **sync finish** spine (not thinner `after_peer_pull`-only). Also keep/extend SESSION-release across that background HTTP where SESSION would otherwise be held — but the acceptance bar is **host lane free for play/Rate/Skip while meet is in flight**, not SESSION-release by itself. Do not fold migrate/reconcile into this ticket (`04`).

**Blocked by:** 01

**Status:** ready-for-agent

- [ ] `refreshDiscovery` / `follow_discovered` peer HTTP does not occupy the host invoke thread for the meet/pull duration
- [ ] `cacheSupplyHeadline` / `live_peers` meets likewise off the host invoke thread (or return without inline meet)
- [ ] Discovery post-ingest uses sync finish (one sync entry point)
- [ ] Rust tests: play/Rate/Skip invoke can complete while a discovery meet is in flight (host-lane / SESSION model as tested in-process)
- [ ] No second `hostExecutor`; no host threading split

## Comments

- Revised after [01 Answer](./01-android-host-lane-probe.md): SESSION-only is insufficient on serial host queues.
- Continues [shell-action-latency 04](../../shell-action-latency/issues/04-session-takeover-release.md); completes [host-queue-peer-meet-stall](../../host-queue-peer-meet-stall/spec.md) gap without splitting hostExecutor.
- Prefactor pointers: `ffi.rs`, `invoke.rs`, `pair_session.rs` (`refresh_discovery`), `peer_sync.rs` (`follow_discovered`), `cache_fill.rs` (`headline`, `live_peers`), explore notes at agent store `shell-startup-latency/explore-02-06.md`.
- Spec: `.scratch/shell-startup-latency/spec.md`.
