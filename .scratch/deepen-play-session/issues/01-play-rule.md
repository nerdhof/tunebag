# 01: Play rule — one pure arm/play refusal planner

**What to build:** Extract **Play rule** (`play_rule.rs`): verb kind → Release | refuse. Wire Listen transport paths, Queue, and Cache fill `locate` / `playablePath` through it. Rejected (Soft or Hard) refused on every kind. `settle_plan` / `play_target_for_intent` skip Rejected so deferred fillup cannot leave a Rejected Sequence head armable. CONTEXT **Play rule** already describes the seam.

**Blocked by:** —

**Status:** ready-for-agent

- [ ] `play_rule.rs` with kinds `BeginAssignment`, `BeginSequence`, `RowPlay`, `Restore`, `Resume`, `Queue`
- [ ] `prepare_transport`, row ▶, restore, resume, Sequence-head Play intent, Queue, `locate` / `playablePath` call Play rule
- [ ] Rejected (Soft or Hard) refused on all of the above; ADR-0017 exemptions remain inputs to `BeginAssignment` only
- [ ] `settle_plan` and/or its callers + `play_target_for_intent` skip Rejected entries
- [ ] Pure unit tests + regression on transport / locate / Queue
- [ ] Verb refusal message strings stay at the verb (Play rule returns a typed refuse; wording may map at call site)

## Comments

- Architecture deepen C2. Unblocks 02 (shared `playback.rs` churn).
- Prefactor pointers: `crates/tunebag-core/src/playback.rs` (`check_*`, `prepare_transport`, `play_target_for_intent`); `cache_fill.rs` (`playable_path` / `locate`); `sequence_committer.rs` Queue refusal; `settle_plan.rs`.
- Product lock: Soft Rejected is not armable (CONTEXT Soft Rejected).
