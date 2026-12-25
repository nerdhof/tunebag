# 03: Shell remote status + Stop-slot control

**What to build:** When mesh mode is playing/paused, local decode idle, and listening Device is another peer: show status in the seekbar label strip; replace Stop chip with blue remote Pause/Play; seek read-only fed by `peerPlayhead`.

**Blocked by:** 01, 02

**Status:** resolved

- [x] Seekbar label strip shows `playing on …` / `paused on …` (seek-preview hover still wins)
- [x] Stop chip → blue remote Pause/Play calling `peerPause` / `peerPlay`
- [x] Large Play stays local takeover; overflow keeps local Stop
- [x] Read-only seek while remote; poll/fallback playhead
- [x] Shell reconciles decode to core `playing` (yield + inbound remote pause/play)

## Acceptance

Phone idle + Mac playing → strip `playing on <Mac>`; blue Pause pauses Mac; strip becomes `paused on …`; blue Play resumes. Unreachable peer: status from Events; control fails fast.
