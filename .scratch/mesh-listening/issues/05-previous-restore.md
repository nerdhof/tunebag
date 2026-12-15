# 05: Previous-restore from Playlog past

**What to build:** Previous on a Playlog past row clears sticky Played or Skipped on that Release, places it at Sequence[0] of the row’s source Intent, **Focus intent** that Intent, sets mesh Current to that Release, mode `playing` on the authoring Device (peer yield).

**Blocked by:** 04 — Advance — Mark played / natural end / Skip

**Status:** ready-for-agent

- [ ] Past entries expose source Intent id from advance time
- [ ] Previous-restore verb: un-Play or un-Skip, Sequence[0] place + fillup, Focus, Current, play + yield
- [ ] Shell ◀ / Previous on past rows calls restore (not cushion-only replay at old playhead alone)
- [ ] Synced Peer sees Focus + Current + Sequence head after restore
- [ ] Automated tests for Played and Skipped restore paths

## Acceptance

Mark played (or Skip) a Release, then Previous on its past row → that Release is Focused Intent’s Sequence[0] and Current, playing on this Device; sticky Played/Skipped cleared so it is eligible again; peer Playlog matches after sync.
