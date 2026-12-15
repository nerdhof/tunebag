# 01: No inline meet on host queue + Journal scope

**What to build:** Stop unreachable-Peer mTLS meet from blocking Android host invokes and Journal readers so cached playback and Activity work with no live Peer.

**Status:** resolved

## Acceptance

- [x] `peersSnapshot` does not call `meet` inline; uses cached live peer ids.
- [x] `live_peers` does not hold Journal across `meet`.
- [x] Fill `pass` skips `live_peers` when no missing Assignments and no cover targets.
- [x] `cacheSupplyHeadline` returns empty/ready before any meet (Python order).
- [x] TunebagOnlineCoordinator single-flights peers/fill polls.
- [x] Regression: `crates/tunebag-core/tests/peer_meet_stall.rs` + coordinator single-flight test.

## Working notes

Symptom: Android, peer offline / mobile network only; current+next already cached; Activity empty (early wait). Not an origin-fetch gap.
