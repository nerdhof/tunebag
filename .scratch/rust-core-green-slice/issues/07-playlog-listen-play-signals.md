# 07: Playlog listen + Shell play signals

**What to build:** Rust serves Playlog/Player snapshots and the Shell play-signal invokes (transport, playhead, Mark played, Skip, Stop, pause, seek as needed) so a listener can play from Playlog on a peer-filled bag.

**Blocked by:** 06

**Status:** ready-for-agent

- [ ] `playlog` / `playerState` (and related) return Device-owned DTOs Shell already expects
- [ ] beginTransport / playable path handoff works with Shell-owned decode
- [ ] Playhead, Mark played, Skip, Stop, pause, seek behave per product rules (incl. fillup side effects for Played/Skip where required)
- [ ] Bridge tests cover play signal round-trip at the Device core API seam
