# 01: CONTEXT + UI-ACTIONS: ShellViewHub vocabulary

**What to build:** Document **ShellViewHub** as the Flutter Shell’s in-process subscribe/apply hub for Device core section snapshots (soft/hard apply, pending overlay, Cache patch). Keep **ViewSnapshotStore** companion/UI-listener-only. UI-ACTIONS states that the Shell mirrors verb semantics via Device core API + ShellViewHub, not REST/SSE. No new ADR.

**Blocked by:** None (can start immediately).

**Status:** ready-for-agent

- [ ] CONTEXT defines ShellViewHub and distinguishes it from ViewSnapshotStore / ViewNoticeBus / Catalog projection
- [ ] UI-ACTIONS cross-links Shell reactivity to ShellViewHub + Device core API (companion store remains browser-only)
- [ ] No new ADR; ADR-0013 packaging decision left intact
