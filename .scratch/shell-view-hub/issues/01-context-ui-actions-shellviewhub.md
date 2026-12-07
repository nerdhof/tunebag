# 01: CONTEXT + UI-ACTIONS: ShellViewHub vocabulary

**What to build:** Document **ShellViewHub** as the Flutter Shell’s in-process subscribe/apply hub for Device core section snapshots (soft/hard apply, pending overlay, Cache patch). Keep **ViewSnapshotStore** companion/UI-listener-only. UI-ACTIONS states that the Shell mirrors verb semantics via Device core API + ShellViewHub, not REST/SSE. No new ADR.

**Blocked by:** None (can start immediately).

**Status:** resolved

- [x] CONTEXT defines ShellViewHub and distinguishes it from ViewSnapshotStore / ViewNoticeBus / Catalog projection
- [x] UI-ACTIONS cross-links Shell reactivity to ShellViewHub + Device core API (companion store remains browser-only)
- [x] No new ADR; ADR-0013 packaging decision left intact

## Answer

CONTEXT now has a **ShellViewHub** glossary entry. It is the Shell's in-process subscribe/apply hub on the Device core API. It holds last-applied section DTOs, a pending overlay keyed `(section, entityId, verb)`, soft/hard apply, and Cache patch. The entry is explicitly distinct from ViewSnapshotStore (companion browser, UI listener/SSE), ViewNoticeBus (the Device invalidation spine, section ids only), and Catalog projection. The ViewSnapshotStore entry and the docs index line cross-reference it. UI-ACTIONS gains a Shell bullet under Backend ↔ UI, rule 9 "Shell reactivity", and an intro sentence. All three state that the Shell uses the Device core API + ShellViewHub and that ViewSnapshotStore stays companion-only. No ADR was added or edited; ADR-0013 is untouched. Three contract tests were added to `tests/test_native_shell_domain_docs.py`, and the file passes (10 tests).

- Branch: `ticket/shell-view-hub-01-context-ui-actions`
- Tip commit: `d79a8eebbf410811ea17f4a516f36072fd22c5d2`
- Worktree: `/Users/wabu/pro/tunebag-wt-svh-01`
- Integrate tip `5d92874` was merged (no-op, already up to date).
