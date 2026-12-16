# 04: Advance — Mark played / natural end / Skip

**What to build:** Skip, Mark played, and natural end retire the mesh **Current Release** into Playlog past (Skipped or Played + Last heard), run Sequence fillup on every Intent that listed it, then set a new Current from the **Focused Intent** (local File on the authoring Device preferred; Sequence[0] stopped if none local; nothing left → no Current, stopped). No wrap. Skip is immediate sticky Skipped (pending delay removed). Past rows record source Intent id for later Previous.

**Blocked by:** 02 — Focus intent + Playlog upcoming = Sequence; 03 — Play intent + Pause / Stop Listening mode

**Status:** resolved

- [x] Mark played / natural end: Played + Last heard + past + fillup + new Current from Focus; mode `playing` when local File else `stopped`
- [x] Skip: immediate sticky Skipped + past + same advance spine; no 5-minute pending skip
- [x] Advances follow Focused Intent for the next Current even if Current was from another Intent
- [x] No wrap when Focus Sequence exhausted
- [x] Drop still refuses mesh Current; automated listen/playlog tests green

## Acceptance

Playing Jazz while Focused on Techno: Skip → Jazz in past as Skipped, new Current from Techno, peers agree after sync. Mark played / natural end same with Played. Empty/exhausted Focus → stopped, no offset 0. No wrap.

## Comments

- **2026-12-16:** Resolved in `230647e` (core + Shell wiring). Rust: Skip / Mark played / natural end share one `advance`: retire the **mesh Current** (Catalog; any Device) -> Played (`last_heard` + `played`) or immediate sticky `skipped` (no Last heard), both with optional `intent_id` = **source Intent** (the Intent this Device played it from, else the Focus/hint if it lists it, else any Intent listing it; projection keeps it LWW in `past_source_intents`, plus `skipped_at_by_mix` for ordering) -> `commit_fillup_all` (every Intent) -> next Current from the **Focused Intent** (fallback when nothing is Focused: `intentId` hint, else the source Intent; no Focus Event written): first complete local File pulled to front -> `playing` + peer yield; none local -> Sequence[0] `stopped` + not-local `message`; empty -> `current_release_set null` + `stopped`. The retired Release is excluded from candidates (fillup may re-queue Played/Skipped ones at the back when the Catalog is exhausted - existing ADR-0009 behaviour - so exclusion is what makes "no wrap" real). `skip` / `markPlayed` reply `{mixId|null, retiredMixId, playing, message?}`; Skip refuses with no mesh Current; `markPlayed {mixId: other}` still just marks Played. Removed `commitPendingSkips`, pending-skip buffer, `set_skip_delay_seconds`, `continue_next`, `next_local_assigned` (wrap). `intentSequenceDrop` now refuses the mesh Current for any Intent (Stop keeps Current, so it stays refused until Skip). Playlog past now lists Played (by Last heard) **and Skipped** (by Skip time) with `past_kind` + `source_intent_id` (ticket 05 input). Tests (`playlog_listen.rs` +skip/advance/natural-end/mark/peer-sync cases, `annotate.rs`): all green; README matrix updated. Shell: dropped `commitPendingSkips`, `skip` / `markPlayed` return `String?` (null when stopped), advances load with `armCore: false`, and the cache-miss auto-skip is removed (it would now write a sticky Skipped for a Release that is merely not downloaded). Known gaps: (1) `playlog` offset 0 / `current_mix_id` still read this Device's local transport, so a Peer that never armed the Release shows Current only in the Catalog (`playerState.listening_mode` / snapshot), not at offset 0 - needs a follow-up on ticket 02/03 semantics; (2) `playablePath` requires an assignment on this Device for the Intent id passed, so a zero-hour Focus Intent can still fail the Shell's decode handoff (pre-existing); (3) Python escape hatch has no advance semantics (Played/Skipped extra `intent_id` key is ignored there; `tests/test_tunebag_core_listen.py` updated but cannot run here - both tests already fail at base on `[SSL] PEM lib` / peer fill); (4) UI-ACTIONS still mentions the Skip delay (ticket 06); (5) 4 pre-existing Shell failures (`playlog_scroll_test`, `review_fix_test`) unchanged.
