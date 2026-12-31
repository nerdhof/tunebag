# 01: Play rule — one pure arm/play refusal planner

**What to build:** Extract **Play rule** (`play_rule.rs`): verb kind → Release | refuse. Wire Listen transport paths, Queue, and Cache fill `locate` / `playablePath` through it. Rejected (Soft or Hard) refused on every kind. `settle_plan` / `play_target_for_intent` skip Rejected so deferred fillup cannot leave a Rejected Sequence head armable. CONTEXT **Play rule** already describes the seam.

**Blocked by:** —

**Status:** resolved

- [x] `play_rule.rs` with kinds `BeginAssignment`, `BeginSequence`, `RowPlay`, `Restore`, `Resume`, `Queue`
- [x] `prepare_transport`, row ▶, restore, resume, Sequence-head Play intent, Queue, `locate` / `playablePath` call Play rule
- [x] Rejected (Soft or Hard) refused on all of the above; ADR-0017 exemptions remain inputs to `BeginAssignment` only
- [x] `settle_plan` and/or its callers + `play_target_for_intent` skip Rejected entries
- [x] Pure unit tests + regression on transport / locate / Queue
- [x] Verb refusal message strings stay at the verb (Play rule returns a typed refuse; wording may map at call site)

## Comments

- Architecture deepen C2. Unblocks 02 (shared `playback.rs` churn).
- Prefactor pointers: `crates/tunebag-core/src/playback.rs` (`check_*`, `prepare_transport`, `play_target_for_intent`); `cache_fill.rs` (`playable_path` / `locate`); `sequence_committer.rs` Queue refusal; `settle_plan.rs`.
- Product lock: Soft Rejected is not armable (CONTEXT Soft Rejected).

## Answer

`play_rule::decide` (`crates/tunebag-core/src/play_rule.rs`) is the one arm / locate / Queue refusal: verb kind, Catalog state, `PlayView` and local File presence in, typed `PlayRefusal` out; verbs keep the wording (`play_refusal` in `playback.rs`). Settle, Sequence-head Play intent and `play_target_for_intent` pass over Rejected Releases, and Playlog's `is_playable_file` moved into the module. CONTEXT **Play rule** and the Soft Rejected not-armable sentence are restored from `3a76309` (the text above saying CONTEXT already had them was out of date).

- `938b028` feat(core): refuse Rejected Releases through one Play rule
- `integrate/deepen-play-session` merged: already up to date at `77e3053`

Behavior changes beyond the Rejected refusals:

- `playablePath` now shares `beginTransport`'s exemptions: a local retained previous or Played Release resolves even with no Assignment on this Device (was "intent has no assignment on this device").
- `mixReject` on the Release being decoded does not advance, so a later seek reload or Album track load for it is refused.
- A Sequence holding only Rejected Releases makes `playIntent` refuse "intent has an empty sequence"; an all-Rejected Assignment makes an unnamed `beginTransport` refuse "intent has no assignment on this device".

Tests: `cargo test -p tunebag-core` 545 passed, 2 failed, both also failing without this change: `annotate_notices::annotate_verbs_notify_exactly_the_sections_their_events_touch` (also marks `player`) and `catalog_maintenance::tests::rejected_release_fills_up_before_the_verb_returns`.
