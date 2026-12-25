# 03: Shell remote status + Stop-slot control

**What to build:** When mesh mode is playing/paused, local decode idle, and listening Device is another peer: show status in the seekbar label strip; replace Stop chip with blue remote Pause/Play; seek read-only from Event-log Playhead.

**Blocked by:** 01, 02

**Status:** resolved

- [x] Seekbar label strip shows `playing on …` / `paused on …` (seek-preview hover still wins)
- [x] Stop chip → blue remote Pause/Play calling `peerPause` / `peerPlay`
- [x] Large Play stays local takeover; overflow keeps local Stop
- [x] Read-only seek while remote; Event-log Playhead only (no live `peerPlayhead` poll — battery/network)
- [x] Remote rail: blue solid to known Playhead + dashed ≤15m uncertainty while mesh `playing` (grey solid when offline)
- [x] Shell reconciles decode to core `playing` (yield + inbound remote pause/play)

## Acceptance

Phone idle + Mac playing → strip `playing on <Mac>`; blue Pause pauses Mac; strip becomes `paused on …`; blue Play resumes. Unreachable peer: status from Events; control fails fast.

## Follow-up

Dropped the 2s remote seekbar `peerPlayhead` poll: continuous mTLS while another Device is audible drained radio/battery for little value. Seek shows hub `position_seconds` until Sync/refresh. Takeover still fetches once in core (ADR-0019). Remote rail paints blue solid known + dashed ≤15m (durable report window) while playing; paused/offline = solid only.
