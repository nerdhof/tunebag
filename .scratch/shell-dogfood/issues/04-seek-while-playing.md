# 04: Seek while playing (same-file)

**What to build:** Scrubbing the Player seekbar while audio is playing must move decode and the seekbar to the sought position without requiring pause first. Pause → seek → unpause already works; same-file seek while playing does not.

**Blocked by:** —

**Status:** resolved

- [x] Same-file seek while playing: decode pause → seek → play (decode-only; do not clear core playing)
- [x] In-flight seek gates position ticks so stale playheads cannot overwrite the sought position
- [x] Same-file seek while paused stays paused (no auto-start)
- [x] Cross-track seek / `_loadAndPlay` unchanged
- [x] Regression tests in `shell_playback_controller_test.dart`

## Acceptance

Play a Mix or Album track in the macOS Shell, scrub the seekbar while playing: audio and bar jump to the new position. Pause is not required.

## Answer

`ShellPlaybackController.seek` same-file branch now pause→seek→play on decode when playing (no core `pause()`), with `_seeking` gating stale position ticks. Tests: `same-file seek while playing`, `same-file seek while paused stays paused`, `stale position ticks during seek do not clobber playhead` in `shell_playback_controller_test.dart`.

### Follow-up: click while playing

Drag worked after the decode fix; **click** while playing still no-oped because `PlayerSeekbar` cleared `_dragging` before `onSeek` finished and had no `onChangeStart` freeze — live decode ticks rebuilt `Slider.value` mid-tap. Fix: freeze on `onChangeStart`, hold `_dragging` until `onSeek` completes. Test: `player_seekbar_test.dart`.
