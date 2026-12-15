# 02: Focus intent + Playlog upcoming = Sequence

**What to build:** Choosing an Intent in the Playlog dropdown runs **Focus intent** (Event-log). Playlog upcoming shows that Intent’s full **Sequence** on every Device after sync—even with zero device hours—while offset 0 remains the mesh **Current Release** when one exists (may be another Intent). Assignment no longer clips upcoming.

**Blocked by:** 01 — Mesh listening Events + Catalog projection

**Status:** resolved

- [x] Device-core **Focus intent** verb appends Focused Intent Event (no Current / mode / yield change)
- [x] Playlog upcoming = Focused Intent Sequence order (omit Current if listed); not Assignment prefix
- [x] Shell Playlog Intent dropdown commits Focus intent (not local-only browse)
- [x] After Peer sync, a second Device’s Playlog upcoming matches the Focused Sequence
- [x] Automated playlog / Shell tests cover Focus without changing Current

## Acceptance

On Device A, Focus Intent Techno via Playlog dropdown → Device B (synced) shows Techno’s full Sequence as upcoming. Current song unchanged. A Device with 0 hours on Techno still sees the full upcoming list.

## Comments

- **2026-12-16:** Resolved in `2e9d46e` (core) + `e4cc677` (Shell). Rust: `focusIntent` verb appends only `focused_intent_set` (re-Focus no-op, unknown intent refuses); `playlog` upcoming = Focused Intent's full Sequence minus Current (Assignment/hours no longer clip; ◀ cushion row stays at -1 not duplicated in upcoming); response adds `focused_intent_id`; `intentId` arg is only a fallback until something is Focused (optional now). Shell: `PlaylogController.selectIntent` calls `focusIntent` (refusal keeps old pick + `lastError`) and follows a synced `focused_intent_id` from the snapshot. Tests: `crates/tunebag-core/tests/playlog_listen.rs` (Focus leaves Current/transport alone, zero-hours full Sequence, Current omitted, two-bag ingest shows Focused Sequence), `annotate.rs` updated, `apps/shell/test/playlog_controller_test.dart`. Existing tests encoding the old Assignment-clip/after-Current behavior were rewritten. Known: Sequence entries *before* Current now list as upcoming (spec-literal; ticket 03 pulls Current to Sequence[0]). Pre-existing Shell failures on baseline (not touched): 4 in `playlog_scroll_test.dart` / `review_fix_test.dart`. Python escape hatch not given the verb.
