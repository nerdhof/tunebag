# 05: Soft Skip target owned by Device core

**What to build:** Device core publishes optional `soft_skip_target_seconds` on `playerState` (null when no soft seek remains). Pure planner next to album timeline helpers (bookmark floor → next Album track → +5 min). Shell Soft Skip uses that field + arm window + decode seek only; delete Dart copies of the target/timeline rule. Write a short ADR: core owns Soft Skip **target**; Shell seeks (clarifies ADR-0013 “seek only” vs ADR-0019 position ownership). CONTEXT Soft Skip already matches.

**Blocked by:** 04

**Status:** ready-for-agent

- [ ] Pure Soft Skip target planner in core; `playerState` includes `soft_skip_target_seconds`
- [ ] Shell `softSkipTarget` / timeline helpers become pass-through of core’s field; arm window stays Shell
- [ ] Short ADR landed and linked from CONTEXT Soft Skip / ADR README
- [ ] Core unit tests for target choice; Shell Soft Skip / seekbar tests updated to hub field
- [ ] No change to hard Skip / sticky Skipped Event path

## Comments

- Architecture deepen C5. ADR at this ticket only (not earlier).
- Prefactor pointers: `apps/shell/lib/playback/soft_skip_policy.dart`; `shell_playback_controller.dart`; `player_seekbar.dart`; `crates/tunebag-core/src/playback.rs` (`track_start`, bookmark floor); `release_cache.rs` (`album_timeline_location`); historical [shell-soft-skip](../../shell-soft-skip/spec.md).
