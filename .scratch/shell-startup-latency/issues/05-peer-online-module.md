# 05: Peer-online module

**What to build:** One **Peer-online** module owns live-peer truth, FGS keep/drop gates, and Metered push from OS network adapters. Replace the three-way ownership across Dart `TunebagOnlineCoordinator`, Android Activity/FGS callbacks, and core `live_peer_ids` side effects. Cache fill status reaches the Shell via ShellViewHub / light notices — never an attach-time full `cacheSnapshot` (already forbidden on cold path by `03`; this ticket owns the replacement). Add **Peer-online** to CONTEXT.md.

**Blocked by:** 04

**Status:** ready-for-agent

- [ ] One Peer-online module interface; FGS and Metered are callers/adapters
- [ ] Live-peer truth no longer only a fill-probe side effect at boot
- [ ] No attach-time full cacheSnapshot; fill status via hub / light notices
- [ ] Tests lock ownership / Metered + FGS gate through the module
- [ ] CONTEXT glossary: Peer-online

## Comments

- Aligns with shell-dogfood 13 without a chrome epic.
- Prefactor pointers: `apps/shell/lib/cache/tunebag_online_coordinator.dart`, `tunebag_online_port.dart`, Android `TunebagOnlineService` / `MainActivity` network callbacks, `cache_fill.rs` (`live_peer_ids`), `pair_session.rs` (`peers_snapshot`).
- Spec: `.scratch/shell-startup-latency/spec.md`.
