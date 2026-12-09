# 08: Annotate — Rate / Tag / Reject / Un-reject / Drop

**What to build:** Mid-listen curation works on Rust: Rate, Tag, Reject, Un-reject, and Drop append the right Events (Drop trim + fillup, no durable Drop Event), fire section notices, and survive Sync to a Python Peer.

**Blocked by:** 02, 05, 07

**Status:** resolved

- [x] Rate / Tag add-remove / Reject / Un-reject invokes append merge-compatible Events
- [x] Drop updates Sequence via fillup semantics (ADR-0010); no durable Drop Event
- [x] Catalog maintenance side effects those verbs require (fillup / Cache re-kick as applicable) run
- [x] Section notices emit for affected sections so ShellViewHub soft-applies
- [x] After Sync, Python Peer Catalog reflects the curation
- [x] Bridge tests cover annotate + notice at the Device core API seam

## Answer

Rust Shell curation works mid-listen. Rate, Tag add/remove, Reject and Un-reject append merge-compatible Events. Drop trims the Sequence and fills up per ADR-0010, with no durable Drop Event. Reject and Un-reject run the fillup and file-delete maintenance (soft window, pending-skip cancel). Section notices fire for the sections each verb touches, so ShellViewHub soft-applies. After Sync, the Python Peer Catalog reflects the curation (`annotate.rs`, `session.rs`, `invoke.rs`, `journal.rs`).

Verified: `cargo test -p tunebag-core` is green, including `annotate`, `annotate_notices`, `invoke_matrix`, `ffi_abi`, `fresh_bag` and the existing listen/playlog suites. `tests/test_tunebag_core_annotate.py` passes (1 test: Rust Shell curation reaches the live Python Peer Catalog after Sync).

Ticket commits: Rate / Tag `a993de9`, Reject / Un-reject `b1eb2f5`, Drop + notices + matrix docs `398ef2f`, tip `7055f69` (test(core): Rust Shell curation reaches a Python Peer Catalog after Sync). Merge: `a924aa3` (merge: rust-core-green-slice ticket 08 annotate).
