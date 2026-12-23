# 01: Resume age, soft Skip, seekbar markers

**What to build:** Age-gate Playhead auto-resume at 10 minutes; expose stale playhead as `bookmark_seconds`; soft-first Skip in the Shell (bookmark / next track / +5 min, 3s double → hard Skip); blue/green `[` markers on the Player seekbar.

**Blocked by:** —

**Status:** ready-for-human

- [x] Shared Rust `resume_position_seconds` used by `prepare_transport` and `playable_path`
- [x] `player_state` age-gates idle position + adds `bookmark_seconds`
- [x] Shell `skip` / `mediaSkipNext` soft-then-hard policy
- [x] Seekbar `[` markers + hover/click label then seek
- [x] Tests + UI-ACTIONS update

## Acceptance

Stale playhead (>10 min) → Play starts at 0, green bookmark shown; Skip in first 10s seeks to bookmark; Album Skip → next track; Mix Skip → +5 min; second Skip within 3s → sticky Skipped + next Release. OS Next matches Player Skip.

## Comments

- Plan: soft skip playhead (Cursor). Hard Skip verb unchanged.
- **2026-12-22:** Implemented. Rust `resume_position_seconds` / `bookmark_seconds` (10 min); Shell soft-then-hard Skip; seekbar `[` markers. Tests: `playlog_listen` (67), Shell soft-skip + seekbar.
