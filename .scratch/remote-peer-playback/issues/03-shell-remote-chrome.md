# 03: Shell remote status + full remote cover transport

**What to build:** When mesh mode is playing/paused, local decode idle, and listening Device is another peer: show status in the seekbar label strip; violet remote Pause/Play / Mark played / Skip on the cover; mark-sized local Play above remote play for takeover; seek read-only from Event-log Playhead.

**Blocked by:** 01, 02

**Status:** resolved

- [x] Seekbar label strip shows `playing on …` / `paused on …` (seek-preview hover still wins)
- [x] Large disc → violet remote Pause/Play calling `peerPause` / `peerPlay`
- [x] Mark played + Skip → violet remote `peerMarkPlayed` / `peerSkip` (hard skip; soft-skip local-only)
- [x] Mark-sized normal `Play here` vertically above remote play/pause for local takeover; overflow keeps local Stop
- [x] Read-only seek while remote; Event-log Playhead only (no live `peerPlayhead` poll — battery/network)
- [x] Remote rail: violet solid to known Playhead + angled-stripe ≤15m uncertainty while mesh `playing` (grey solid when offline)
- [x] Shell reconciles decode to core `playing` (yield + inbound remote pause/play)

## Acceptance

Phone idle + Mac playing → strip `playing on <Mac>`; violet Pause pauses Mac; strip becomes `paused on …`; violet Play resumes. Violet Mark played / Skip advance on Mac. Small `Play here` takes over locally. Unreachable peer: status from Events; control taps fail fast.

## Follow-up

Dropped the 2s remote seekbar `peerPlayhead` poll: continuous mTLS while another Device is audible drained radio/battery for little value. Seek shows hub `position_seconds` until Sync/refresh. Takeover still fetches once in core (ADR-0019). Remote rail paints violet solid known + angled stripes ≤15m (durable report window) while playing; paused/offline = solid only.

Chrome moved off the Stop-slot swap: full violet remote transport on the cover with local takeover above remote Pause/Play.
