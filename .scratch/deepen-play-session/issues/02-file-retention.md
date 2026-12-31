# 02: File retention — one pure keep/sweep planner

**What to build:** Extract **File retention** as a pure planner (Soft→Hard due ids, prune candidates given keep set, retire-delete eligibility). Playback passes keep set explicitly (`current` + previous-File cushion) each call. Remove Cache fill’s Weak / pushed-Current back-edge used for prune. Presence announce stays with Journal holders (Listen / Cache fill); planner only names ids. CONTEXT **File retention** already describes the seam.

**Blocked by:** 01

**Status:** ready-for-agent

- [ ] Pure File retention module (hard-due, prune_candidates, retire eligibility; Soft / Played / Skipped keep-bytes rules live only here)
- [ ] Playback supplies keep set on each prune/sweep call; Cache fill / annotate / catalog_maintenance ask the planner
- [ ] Cache fill no longer holds Weak→Playback or a pushed Current copy for prune keep
- [ ] `announce_presence` remains on Journal-holding callers (ADR-0015); no Journal inside the planner
- [ ] Pure unit tests; prune/Soft→Hard/retire regressions green

## Comments

- Architecture deepen C3. Residual after architectural-consistency 01 (`ensure_complete`).
- Prefactor pointers: `playback.rs` (`is_soft_rejected`, `hard_rejected_ids`, `unassigned_local_ids_to_prune`, prune/announce); `cache_fill.rs` (`commit_reject_file_deletes`, `playback_prune_keep`, `prune_unassigned_files`, `announce_presence`, `set_current_mix` / `set_playback_for_prune`); `annotate.rs` Soft→Hard sweep.
