# 06: ListenAction for Focus / Skip-to / Play intent / resume

**What to build:** One Shell ListenAction module maps Focus intent, Skip-to, Play intent, resume, and Previous onto existing Device core verbs. Playlog and Player share Focus; drop the Focus optimistic empty-items wipe. Soft-first Skip stays SoftSkipPolicy, then hard `skip`.

**Blocked by:** 05 — retained_previous on playerState for ◀

**Status:** ready-for-agent

- [ ] ListenAction owns Focus / Skip-to / Play intent / resume / Previous mapping
- [ ] Playlog and Player Focus use the same path (no divergent optimistic wipe)
- [ ] Focus optimistic empty Playlog wipe removed; hub refresh + core refuses suffice
- [ ] Soft Skip remains SoftSkipPolicy before hard Skip
- [ ] Row ▶ / toolbar Play intent / Previous behaviours match UI-ACTIONS and ADR-0017
