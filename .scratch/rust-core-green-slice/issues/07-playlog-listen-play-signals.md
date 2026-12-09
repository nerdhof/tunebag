# 07: Playlog listen + Shell play signals

**What to build:** Rust serves Playlog/Player snapshots and the Shell play-signal invokes (transport, playhead, Mark played, Skip, Stop, pause, seek as needed) so a listener can play from Playlog on a peer-filled bag.

**Blocked by:** 06

**Status:** resolved

- [x] `playlog` / `playerState` (and related) return Device-owned DTOs Shell already expects
- [x] beginTransport / playable path handoff works with Shell-owned decode
- [x] Playhead, Mark played, Skip, Stop, pause, seek behave per product rules (incl. fillup side effects for Played/Skip where required)
- [x] Bridge tests cover play signal round-trip at the Device core API seam

## Answer

Rust Shell now listens from Playlog on a Peer-filled bag. `playlog` / `playerState` return the Device-owned DTO shapes Python's `DeviceCoreApi` produces, with the same upcoming order and truncation flag (`playback.rs`, `playlog.rs`, `invoke.rs`). `beginTransport` arms the Release, and `playablePath` hands the local file to the Shell-owned decode. Playhead, Last heard, Played, Skip, Stop, pause and seek are implemented per product rules. Played and committed Skip write the fillup Sequence / Assignment (`sequence.rs`, `session.rs`, `release_cache.rs`). Play signals emit Events through the Event log.

Verified: `cargo test -p tunebag-core` is green (40 `playlog_listen` cases plus `listen_notices`, `invoke_matrix`, `golden_parity`, `event_log_interop_export`). `tests/test_tunebag_core_listen.py` passes (2 tests, Rust Shell against a live Python Peer, Python projects the Events). Ticket 06 cache-fill and sync interop tests still pass after the merge.

Ticket commits: feature `6862cd0`, docs `6978cc5`, tip `0aa9d1b` (feat(core): playlog, player state and Shell play signals). Merge: `1dd4a6a` (merge: rust-core-green-slice ticket 07 playlog listen).
