# 03: Takeover Playhead in Device core

**What to build:** Becoming audible on an existing mesh Current (Resume listening and other takeover arms) takes the live Peer Playhead inside Device core: sync yield + position **outside** the Journal lock, then arm transport (fallback to Event-log Playhead). Shell stops fetching Peer playhead and patching via `reportPlayhead` after arm. Record [ADR-0019](../../../docs/adr/0019-takeover-playhead-in-core.md) (reopens remote-peer-playback’s Shell-side fetch; cites ADR-0011 / ADR-0013). Link the ADR from CONTEXT Resume listening / Playback bullets if wording must change.

**Blocked by:** None (can start immediately; Listening track)

**Status:** ready-for-agent

- [ ] One core path arms from live Peer Playhead on takeover (Journal unlocked for the Peer call)
- [ ] Shell no longer runs Peer-playhead-for-takeover or post-arm playhead patch (incl. armed load paths)
- [ ] Core tests lock resume / takeover from live Peer position; yield ordering preserved
- [ ] ADR-0019 landed and linked from CONTEXT where Resume listening / Playback wording needs it
- [ ] Product refusals for paused-resume age-gate / not-local File stay as today

## Comments

- Architecture deepen C3. Unblocks 04 (same Shell surface — avoid fighting it twice).
- Prefactor pointers: Shell `_peerPlayheadForTakeover` / `resumeListening` patch; core `resume_listening`, `arm_transport`, Peer yield; Journal→Playback lock order comment on `with_locked_listen`.
- remote-peer-playback deliberately chose Shell fetch; this ticket reopens that with an ADR.
