# 02: SESSION-release for discovery + headline

**What to build:** Extend the FFI SESSION plan/fetch/commit seam (already used by `syncCatalog`, peer RPCs, takeover) to **`refreshDiscovery` / `follow_discovered`** and **`cacheSupplyHeadline` / `live_peers` meets**. Discovery post-ingest must reuse the **sync finish** spine (not the thinner `after_peer_pull`-only path) so there is one sync entry point. Do not fold Journal-lock disk migrate/reconcile into this ticket (that is `04`).

**Blocked by:** 01

**Status:** ready-for-agent

- [ ] `refreshDiscovery` / `follow_discovered` release SESSION across peer HTTP; commit via sync finish
- [ ] `cacheSupplyHeadline` / `live_peers` meets release SESSION across HTTP (same pattern)
- [ ] Dual discovery vs syncCatalog post-ingest entry point removed or unified
- [ ] Rust tests lock the release behavior (mirror takeover/syncCatalog tests)
- [ ] Android host lane can serve play/Rate/Skip while rediscovery meet is in flight

## Comments

- Continues [shell-action-latency 04](../../shell-action-latency/issues/04-session-takeover-release.md) and completes the gap left by [host-queue-peer-meet-stall](../../host-queue-peer-meet-stall/spec.md).
- Prefactor pointers: `crates/tunebag-core/src/ffi.rs`, `invoke.rs` (`is_peer_rpc_method`, `sync_catalog_*`, takeover helpers), `pair_session.rs` (`refresh_discovery`), `peer_sync.rs` (`follow_discovered`, `pull_from`), `cache_fill.rs` (`headline`, `live_peers`).
- Spec: `.scratch/shell-startup-latency/spec.md`.
