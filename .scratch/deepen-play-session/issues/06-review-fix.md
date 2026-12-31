# 06: Review fix

**What to build:** Fix the review findings on `integrate/deepen-play-session` before it merges on.

**Blocked by:** 01, 02, 03, 04, 05

**Status:** resolved

## Answer

1. CONTEXT **File retention**: the keep set is what code passes (this Device's decoding Release while playing, the previous-File cushion, a Release a verb is about to make Current), not the mesh **Current Release**. Ownership now reads retention hook / `Listen`, not "Cache fill and annotate ask the planner". Soft→Hard ignores the keep set; no keep-set parameter added.
2. CONTEXT **Play rule**: accepts the Release or returns a typed refusal; callers choose the Release.
3. CONTEXT Boundaries lists ADR-0020.
4. CONTEXT **Discover**: `in_catalog`, wire key `inCatalog`.
5. Refusal wording is `PlayRefusal::message` beside the type in `play_rule.rs`; `cache_fill.rs` no longer imports from `playback`. Verbs still pass their own Rejected phrase. Strings unchanged.
6. Disk deletes with no verb in flight (fill pass Soft→Hard and prune, Sync finish, `requestFill`) run with Journal and Playback released again: `apply_retention_unlocked` chooses under the locks, `CacheFill::drop_files` deletes and announces. Three tests hold a delete open and take both locks; all three failed before the fix.
7. Retire-delete could never fire, so the call path is gone: `after_retire_fillup`, `delete_retired_file_if_replaced` (and with it the second keep-set recipe) and the deferred runner's follow-up hook. `file_retention::retire_eligible` stays as the stated rule, without a caller.

### Verification

- `cargo test -p tunebag-core --no-fail-fast`: the only failures are `annotate_verbs_notify_exactly_the_sections_their_events_touch` and `rejected_release_fills_up_before_the_verb_returns`, both known before this branch.
- Not run: `cargo fmt` (rustfmt is not installed), Shell tests (no Dart change), any device or desktop smoke.

### Left open

- **Shell search still blocks Play / Rate** on the serial host lane (spec story 3 against "no `hostExecutor` split"). Accepted here.
- **`05381e2`** (hide the bookmark once live catches up) belongs to no ticket. Left in place.
- **Known test failures** in `annotate_notices` and `catalog_maintenance` are not touched.
- **Pause, then prune, on a zero-hour Current** can drop its File, so Resume refuses. Predates the branch; only the glossary was corrected.
- **Choose-then-delete window:** with the locks released, a verb can arm a File between the choice and its delete. Same as before ticket 02, which had closed it by holding the locks.
- **Verb-path deletes** (annotate, Playlog, prune after fillup) still run under the Journal, as they did before the branch.
- **`retire_eligible`** has no caller. Delete it, or give retire-delete a case it can fire on.
