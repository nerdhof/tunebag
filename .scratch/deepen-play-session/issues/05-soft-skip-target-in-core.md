# 05: Soft Skip target owned by Device core

**What to build:** Device core publishes optional `soft_skip_target_seconds` on `playerState` (null when no soft seek remains). Pure planner next to album timeline helpers (bookmark floor → next Album track → +5 min). Shell Soft Skip uses that field + arm window + decode seek only; delete Dart copies of the target/timeline rule. Write a short ADR: core owns Soft Skip **target**; Shell seeks (clarifies ADR-0013 “seek only” vs ADR-0019 position ownership). CONTEXT Soft Skip already matches.

**Blocked by:** 04

**Status:** resolved

- [x] Pure Soft Skip target planner in core; `playerState` includes `soft_skip_target_seconds`
- [x] Shell `softSkipTarget` / timeline helpers become pass-through of core’s field; arm window stays Shell
- [x] Short ADR landed and linked from CONTEXT Soft Skip / ADR README
- [x] Core unit tests for target choice; Shell Soft Skip / seekbar tests updated to hub field
- [x] No change to hard Skip / sticky Skipped Event path

## Comments

- Architecture deepen C5. ADR at this ticket only (not earlier).
- Prefactor pointers: `apps/shell/lib/playback/soft_skip_policy.dart`; `shell_playback_controller.dart`; `player_seekbar.dart`; `crates/tunebag-core/src/playback.rs` (`track_start`, bookmark floor); `release_cache.rs` (`album_timeline_location`); historical [shell-soft-skip](../../shell-soft-skip/spec.md).

## Answer

Core chooses the Soft Skip target (`crates/tunebag-core/src/soft_skip.rs`, pure) and `playerState` publishes it as `soft_skip_target_seconds` (`null` = hard Skip). The Shell seeks there and keeps the arm window. [ADR-0020](../../../docs/adr/0020-soft-skip-target-in-core.md). Commit: `190b5e3`.

- Wire key renamed to snake_case `soft_skip_target_seconds` to match its `playerState` neighbours (was briefly camelCase `softSkipTargetSeconds`). Dart identifiers stay camelCase; only the wire string key is snake_case.
- Shell sends `tickPlayhead` before reading `playerState` for Skip, because core's in-memory playhead trails decode and stands still while a bookmark holds ticks back.
- Deleted from Dart: `softSkipTarget`, `planSoftSeek`, `softSkipForward`, track-duration math. Still in Shell: arm window, sticky bookmark, early-tick suppression, Skip cue, seekbar marker / snap (so the 10s window and 1s floor exist on both sides).
- Behaviour edge: the target now comes from core's bookmark only. If core's bookmark is replaced (Peer sync) while the Shell still holds its sticky one, the cue can name a bookmark Skip no longer seeks to.
- Seekbar tests needed no change (snap does not use the target). Hard Skip / sticky Skipped path unchanged.
- Not done: human smoke. Rebuild the core library with the Shell; a new Shell on an old core reads no target and hard-Skips on the first press.
- Seen, not fixed (predates this ticket): Skip before this Device has armed decode can pick a soft target, then core refuses `seek` with "no current mix".

Tests: `cargo test -p tunebag-core --no-fail-fast` 571 passed, 2 known fails (`annotate_notices`, `catalog_maintenance` rejected fillup). Soft Skip policy + seekbar + playback controller Flutter tests pass; full `flutter test` has 10 fails, the same set as without this change. Packaging / domain-docs pytest 43 passed.
