# 06: Peer Cache fill + playable path

**What to build:** Rust Cache fill pulls File bytes from a live Peer (no origin download required) and exposes playable local paths so the Shell can decode assigned Releases.

**Blocked by:** 05

**Status:** resolved

- [x] `requestFill` (and related Cache invokes) prefer Peer supply; origin remains unimplemented
- [x] Complete Release Files land in local Cache; Cache snapshots / supply headline reflect progress
- [x] `playablePath` (or equivalent) returns local paths for a peer-filled Release
- [x] Full-SKU `origin_fetch` true does not imply origin download works yet
- [x] Interop tests: peer File HEAD/GET fill into Rust bag at the Device core / Peer seam

## Answer

Rust Cache fill now copies each missing Assignment Release from the first live Peer that holds it completely (HEAD probe, streamed pinned-mTLS GET into a `.partial` path, atomic rename; Albums are all-or-nothing) into the Python-compatible `blobs/` layout (`cache_fill.rs`, `release_cache.rs`, `peer_bytes.rs`, `peer_http.rs`). Origin stays unimplemented: unsupplied gaps stay pending, never failed, whatever `origin_fetch` says. `cacheSnapshot` / `cacheSupplyHeadline` use Python's `cache_groups` shapes, `playablePath` returns local paths with Album-timeline mapping, and covers are pulled from the Peer. The Peer listener serves HEAD/GET `/api/files`, `/api/files/{id}/tracks/{n}`, `/api/covers` and `POST /api/fill` behind the pinned-client-cert gate.

Interop is covered by `tests/test_tunebag_core_cache_fill.py` (10 passed against a live Python Peer, both directions, including Python's `HttpPeerBytes` against the Rust listener). `tests/test_tunebag_core_sync.py` (7 passed) now asserts Python's `cache_groups` semantics. `cargo test -p tunebag-core` is green.

Ticket commit: `9d634a3` (feat(core): peer Cache fill, Cache snapshots, playable path and File share). Merge: `4dae04d` (merge: rust-core-green-slice ticket 06 peer cache fill).
