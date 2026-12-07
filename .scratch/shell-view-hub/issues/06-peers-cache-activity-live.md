# 06: Peers / Cache / Activity live via ShellViewHub

**What to build:** Peers, Cache, and Activity tabs drop timer/pull-only freshness and paint from **ShellViewHub**. Existing verbs (pair/confirm/unpair/Sync, Metered, Fill all, etc.) keep working on live sections; Cache patch feeds Cache (and Playlog download cells where already shown).

**Blocked by:** 03 (ShellViewHub facade + fake core)

**Status:** ready-for-agent

- [ ] Activity no longer depends on periodic poll once section push + hub apply work
- [ ] Peers and pairing_session update from hub soft/hard applies
- [ ] Cache updates from replace and patch; Metered / Fill all still work
- [ ] Sync remains Event-log exchange, not a fake reload-UI control
- [ ] Hub/client tests cover live intake for these sections; no long-lived dual refresh path on cut-over tabs
