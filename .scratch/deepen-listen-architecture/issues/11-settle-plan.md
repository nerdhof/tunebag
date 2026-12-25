# 11: Pure SettlePlan for Advance

**Status:** resolved

## What landed

- [`settle_plan.rs`](../../../crates/tunebag-core/src/settle_plan.rs): pure `SettlePlan::{Clear, StopOnHead, Play}` + `settle_plan(...)` from Sequence entries + `has_local`.
- `Listen::apply_settle` + `settle_on_focus` plan→apply; unit tests on plan derivation.
- `set_playback_current` collapses arm / stop-on-head / clear decode+Metered writes (stop verb left as partial keep-current path).

Not a cosmetic `playback.rs` file split — callers still go through `with_listen`; the new **seam** is the pure plan.

## Depends on

Issue 10 (sticky past File keep) so settle/prune evidence stayed clean.
