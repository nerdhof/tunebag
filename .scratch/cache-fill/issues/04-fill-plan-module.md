# 04: Fill plan module

**What to build:** Cache fill chooses what to fetch next through one pure Fill plan module (urgency order, actionable gating, a single origin decision). The fill pass still runs on Cache fill but only executes the planner’s actions (probe / copy / origin / announce / progress) so Metered, Fill now / Fill all, and preferred-origin behavior stay the same and can be locked at the planner interface without standing up the full pass.

**Blocked by:** remote-peer-playback 04 — Resume listening verb (peer + local)

**Status:** ready-for-agent

- [ ] Pure planner owns urgency, actionable, and one origin decision used by both schedule and recheck paths
- [ ] Cache fill pass executes planner actions; product fill behavior unchanged for Metered / overrides / preferred-origin
- [ ] Fill policy unit tests can target the planner (replace don’t layer on the three origin-gate call sites)
- [ ] Peer File HTTP routes and Cover hydrate still live on Cache fill for this ticket (moved in 05 / 06)

## Comments

- Architecture deepen candidate 2a. Work order: after resume-listening; then 05 / 06.
