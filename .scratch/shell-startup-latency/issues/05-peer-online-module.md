# 05: Peer-online module

**What to build:** One **Peer-online** module owns live-peer truth, FGS keep/drop gates, and Metered push from OS network adapters. Replace the three-way ownership across Dart `TunebagOnlineCoordinator`, Android Activity/FGS callbacks, and core `live_peer_ids` side effects. Cache fill status reaches the Shell via ShellViewHub / light notices — never an attach-time full `cacheSnapshot` (already forbidden on cold path by `03`; this ticket owns the replacement). Add **Peer-online** to CONTEXT.md.

**Blocked by:** 04

**Status:** resolved

- [ ] One Peer-online module interface; FGS and Metered are callers/adapters
- [ ] Live-peer truth no longer only a fill-probe side effect at boot
- [ ] No attach-time full cacheSnapshot; fill status via hub / light notices
- [ ] Tests lock ownership / Metered + FGS gate through the module
- [ ] CONTEXT glossary: Peer-online

## Comments

- Aligns with shell-dogfood 13 without a chrome epic.
- Prefactor pointers: `apps/shell/lib/cache/tunebag_online_coordinator.dart`, `tunebag_online_port.dart`, Android `TunebagOnlineService` / `MainActivity` network callbacks, `cache_fill.rs` (`live_peer_ids`), `pair_session.rs` (`peers_snapshot`).
- Spec: `.scratch/shell-startup-latency/spec.md`.

## Answer

_Draft: ticket stays `claimed` until the merger resolves it._

**Peer-online** has one owner per half, not one object across both languages: only Device core can meet Peers, and only the Shell drives the Android service.

- **Core `peer_online.rs`:** sole writer of the live-Peer set (moved out of Cache fill). Fill pass, Cover hydrate, discovery and the headline ask it; any changed set marks `peers` and `cache`. `warmBoot` probes it, so live Peers no longer depend on something needing fill.
- **Shell `lib/peer_online/`:** `PeerOnline` replaces `TunebagOnlineCoordinator` and owns the FGS keep/drop gate and the OS Metered push. `PeerOnlinePort` is the OS adapter. It reads live Peers through the hub `peers` section. No Kotlin change: the Activity / service callbacks already only report facts.
- **Cache fill status:** new Rust-only invoke `fillStatus` (`fill_in_progress` + downloads with titles; no groups, no size walk). `ShellViewHub.fillStatuses` pulls it on `cache` notices, also while heavy Cache pulls are deferred. Attach, the 30 s poll and the end of a Sync pull it too.
- **Fix found on the way:** a fill pass sent its last `cache` notice while still counted as running, so a light status read could stay on "filling". It now sends one more after the pass ends.
- Glossary term **Peer-online** added to `CONTEXT.md`.

### Behavior to know about

- The Android native core must be rebuilt with this Shell; an older `libtunebag_core.so` has no `fillStatus`.
- Peer / fill pull failures from the poll now reach hub errors (they were swallowed).
- Each boot now meets every paired Peer with a Locator once, on a core thread.
- The 30 s poll still reads the last meet; it does not re-probe. "N/M peers online" can be stale until discovery, a fill or the headline meets again (same as before).

### Verification

- New: `peer_online_test.dart` cases (cold-start fill chrome, notices while deferred, live Peers via hub), `warm_boot_learns_live_peers_with_nothing_to_fill`, `tests/fill_status.rs` (failed without the fix), a `fill_status` unit test.
- `cargo test -p tunebag-core` after merging `integrate` at `f4f6a4a`: 527 pass, 2 fail. Both also fail without this change: `annotate_notices` (same assertion) and `rejected_release_fills_up_before_the_verb_returns` (intermittent; 5 of 6 lib runs on `f4f6a4a`).
- `flutter test` before that merge (it brought no Dart changes): 593 pass, 10 fail, the same test names as with this change stashed.
- `pytest tests`: 42 pass, 1 fails (`main.dart` wiring assertion, already noted in `04`).
- Not run: Android build, device or desktop launch, any timing.
