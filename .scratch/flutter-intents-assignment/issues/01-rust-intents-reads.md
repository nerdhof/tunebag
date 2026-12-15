# 01: Rust intentsSnapshot + intentSequence

**What to build:** Port read-only Intent Device-core invokes so the Intents tab and expanded Shared sequence work on Rust.

**Blocked by:** —

**Status:** resolved

- [x] `intentsSnapshot` returns Python `intent_row` shape plus additive `coverage` and top-level `devices`
- [x] `intentSequence` mirrors Python `intent_sequence_snapshot` (entries, local `assignment`, all `assignments`)
- [x] Both removed from `NOT_IMPLEMENTED`; README invoke matrix updated

## Answer

Ported `intentsSnapshot` (intent_row + coverage + devices) and `intentSequence` in `crates/tunebag-core/src/intents.rs`; removed from NOT_IMPLEMENTED; README matrix updated.
