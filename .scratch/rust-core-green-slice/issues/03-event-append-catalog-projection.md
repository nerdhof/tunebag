# 03: Event append + Catalog projection spine

**What to build:** Rust can append and ingest Events on the shared bag layout and project Catalog the same way Python does, so snapshot invokes reflect applied Events (signing, types, per-author seq unchanged).

**Blocked by:** 01

**Status:** resolved

- [x] Local append + foreign ingest + replay rebuild Catalog on the durable bag
- [x] Event types / signing / seq rules match Python Peer interop expectations
- [x] After apply, Device core snapshot invokes (`intents`, peers-related, etc. as applicable) reflect projection state
- [x] Bridge / golden tests cover append → snapshot update at the Device core API seam (not Rust internals)

## Answer

Rust core now appends and ingests Events on the shared bag layout (`event.rs`, `journal.rs`, `projection.rs`) and projects Catalog the same way Python does. Snapshot invokes (`intents`, `cacheSnapshot`, `peersSnapshot`, ...) reflect applied Events, with signing, event types, and per-author seq unchanged. Replay rebuilds Catalog when the snapshot is missing or lags the log, and Python-written snapshots load directly. Section notices are marked on apply (`notice::mark`), which keeps the ticket 02 notice ABI intact; playhead appends stay silent.

Interop is covered both ways: Rust verifies Python-signed fixtures and Python replays Rust-authored events (`tests/test_tunebag_core_events.py`, 5 passed). The C ABI is exercised by `event_notices.rs` and `ffi_notices.rs`.

Tip: `4d995fc` (merge: integrate/rust-core-green-slice into ticket 03)
Merge: `af23144` (merge: rust-core-green-slice ticket 03 event append)
