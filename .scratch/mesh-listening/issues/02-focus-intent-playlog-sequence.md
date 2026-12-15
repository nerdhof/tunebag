# 02: Focus intent + Playlog upcoming = Sequence

**What to build:** Choosing an Intent in the Playlog dropdown runs **Focus intent** (Event-log). Playlog upcoming shows that Intent’s full **Sequence** on every Device after sync—even with zero device hours—while offset 0 remains the mesh **Current Release** when one exists (may be another Intent). Assignment no longer clips upcoming.

**Blocked by:** 01 — Mesh listening Events + Catalog projection

**Status:** ready-for-agent

- [ ] Device-core **Focus intent** verb appends Focused Intent Event (no Current / mode / yield change)
- [ ] Playlog upcoming = Focused Intent Sequence order (omit Current if listed); not Assignment prefix
- [ ] Shell Playlog Intent dropdown commits Focus intent (not local-only browse)
- [ ] After Peer sync, a second Device’s Playlog upcoming matches the Focused Sequence
- [ ] Automated playlog / Shell tests cover Focus without changing Current

## Acceptance

On Device A, Focus Intent Techno via Playlog dropdown → Device B (synced) shows Techno’s full Sequence as upcoming. Current song unchanged. A Device with 0 hours on Techno still sees the full upcoming list.
