# 08: UI-ACTIONS + glossary alignment

**What to build:** Companion reactivity contract documents ViewSnapshotStore: soft vs hard refresh, pending overlay vs confirmed snapshots, section patch for Cache progress, and subscribe-by-section (optional entity). Docs match the CONTEXT glossary term and the landed behavior from tickets 01–07.

**Blocked by:** 07: Contract — remove shallow refresh ownership + retarget remaining scans

**Status:** ready-for-human

- [x] UI-ACTIONS Backend ↔ UI / Reactivity rules describe ViewSnapshotStore as the companion hub
- [x] Soft/hard, pending clear-on-section-apply, and section patch are documented
- [x] Docs do not describe a second Catalog or Event-log fold in the companion
- [x] CONTEXT ViewSnapshotStore entry remains accurate relative to the landed module role

## Comments

- Landed docs: `docs/UI-ACTIONS.md` Backend ↔ UI + Reactivity name ViewSnapshotStore as hub (soft/hard, subscribe-by-section, pending clear-on-`applySection`, `patchSection` for Cache progress). Gaps paragraph ties Cache progress to store confirmed state. `CONTEXT.md` glossary notes replace + section patch share confirmed state.
