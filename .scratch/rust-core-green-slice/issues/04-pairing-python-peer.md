# 04: Pairing session ↔ Python Peer

**What to build:** A Rust-backed Shell completes ephemeral pairing (offer / join / SAS confirm) with a Python Device and records the same trust Events, so Peers show as paired.

**Blocked by:** 03

**Status:** resolved

- [x] `pairSession*` invokes drive PIN/QR offer, join, confirm, cancel/refresh as needed for Shell Peers
- [x] Trust Events append and project so both sides agree on pairing
- [x] Interop proof: Rust Shell ↔ Python Device pairing succeeds
- [x] Bridge tests cover pairing round-trip at the Device core API seam (Python Peer fixture or live agent)

## Answer

Rust Shell now drives ephemeral pairing through `pairSession*` invokes (`pairSessionStart`, `pairSessionStatus`, `pairSessionJoin`, `pairSessionConfirm`, `pairSessionRefresh`, `pairSessionCancel`) over the Device core bridge. Session state lives in `pair_session.rs`, peer HTTP in `peer_http.rs`, and the pairing protocol in `pairing.rs`. Trust Events are appended and projected so both sides agree on pairing; unpair replicates as `device unpaired`.

Interop is covered in both directions with a live Python Peer: Rust guest with Python host, and Python guest with Rust host, parametrized over confirm order (Rust confirms first or Python confirms first). Wrong-PIN rejection, cancel from either side, refresh, and unpair replication are also exercised (`tests/test_tunebag_core_pairing.py`, 9 passed; `cargo test -p tunebag-core` green).

Tip: `293bd4c` (feat(core): ephemeral pairing with Python Peer interop)
Merge: `2918594` (merge: rust-core-green-slice ticket 04 pairing)
