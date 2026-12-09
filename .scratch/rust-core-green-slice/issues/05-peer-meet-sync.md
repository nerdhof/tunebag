# 05: Peer meet (mTLS) + Sync

**What to build:** After pairing, Rust meets the Python Peer over mTLS (ADR-0011) and Sync exchanges Events so Catalog converges (empty Rust bag gains Intents/Releases from the Peer).

**Blocked by:** 04

**Status:** resolved

- [x] Peer meet uses mTLS + cert pin compatible with Python Peer listener
- [x] Event pull / Sync updates local Event log and Catalog
- [x] Discovery or Locator path sufficient for the two-bag proof (mDNS as needed for meet)
- [x] After Sync, relevant snapshots are non-empty from peer-authored Catalog data
- [x] Interop tests: Rust core ↔ Python Device Sync at the bridge / Peer seam

## Answer

Rust meets the Python Peer over mTLS with the pinned Device cert (`peer_http.rs`: `PinnedClient` accepts exactly the pinned DER; protected routes check the client cert against pinned Devices). Sync pulls Events into the local log and projects them into Catalog (`peer_sync.rs`), so an empty Rust bag gains the Peer's Intents and cache groups. Sync is incremental and idempotent; tampered or unpaired-author Events are rejected or buffered, and a Python full replay of the Rust bag agrees.

Interop is covered by `tests/test_tunebag_core_sync.py` (7 passed) against a live Python Peer, including refusal of a non-pinned cert, the no-reachable-peer path, Rust advertising its Locator for Python to meet, Python syncing Rust events over mTLS, and Python nudge making the Rust Shell pull. `cargo test -p tunebag-core` is green.

Tip: `0287447` (feat(core): peer meet over mTLS with cert pin and Event Sync)
Merge: `deeed1f` (merge: rust-core-green-slice ticket 05 peer meet sync)
