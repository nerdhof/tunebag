# 02: File retention — one pure keep/sweep planner

**What to build:** Extract **File retention** as a pure planner (Soft→Hard due ids, prune candidates given keep set, retire-delete eligibility). Playback passes keep set explicitly (`current` + previous-File cushion) each call. Remove Cache fill’s Weak / pushed-Current back-edge used for prune. Presence announce stays with Journal holders (Listen / Cache fill); planner only names ids. CONTEXT **File retention** already describes the seam.

**Blocked by:** 01

**Status:** resolved

- [x] Pure File retention module (hard-due, prune_candidates, retire eligibility; Soft / Played / Skipped keep-bytes rules live only here)
- [x] Playback supplies keep set on each prune/sweep call; Cache fill / annotate / catalog_maintenance ask the planner
- [x] Cache fill no longer holds Weak→Playback or a pushed Current copy for prune keep
- [x] `announce_presence` remains on Journal-holding callers (ADR-0015); no Journal inside the planner
- [x] Pure unit tests; prune/Soft→Hard/retire regressions green

## Comments

- Architecture deepen C3. Residual after architectural-consistency 01 (`ensure_complete`).
- Prefactor pointers: `playback.rs` (`is_soft_rejected`, `hard_rejected_ids`, `unassigned_local_ids_to_prune`, prune/announce); `cache_fill.rs` (`commit_reject_file_deletes`, `playback_prune_keep`, `prune_unassigned_files`, `announce_presence`, `set_current_mix` / `set_playback_for_prune`); `annotate.rs` Soft→Hard sweep.

## Answer

`crates/tunebag-core/src/file_retention.rs` (pure) is the one place for `hard_due`, `prune_candidates` (explicit keep set), `retire_eligible`, `is_soft_rejected` and the Soft window. `Listen` applies it, with one delete-and-announce path; `Playback::keep_set` supplies the decoding Release + previous-File cushion. Cache fill's own sweep, prune and `Weak<Playback>` are gone: a fill pass calls a retention hook the session installs (`catalog_maintenance::retention_for_fill`). CONTEXT **File retention** restored from `3a76309`.

Code: `cba5931`.

Behaviour notes:

- The keep and delete rules are unchanged. The pass-end prune now deletes while holding Journal + Playback (before: deletes ran unlocked), so there is no window between choosing and deleting.
- The keep set holds the local decoding Release only while decoding (as before), not the mesh Current as such. The Soft -> Hard sweep takes no keep set (as before).
- Three tests raced the background fill pass and were made deterministic (`unreject_appends_…`, `mark_played_retires_…`, `skip_is_an_immediate_…`). The old code also pruned the un-rejected File once the pass finished.

Open: retire-delete cannot fire. `after_retire_fillup` passes only Played / Skipped ids to it, and those keep their bytes. This predates the ticket and was preserved; decide whether to delete it (and drop "retire-delete eligibility" from CONTEXT) or change the rule.

Tests: `cargo test -p tunebag-core`; only the two known fails (`annotate_verbs_notify_exactly_…`, `rejected_release_fills_up_before_the_verb_returns`).
