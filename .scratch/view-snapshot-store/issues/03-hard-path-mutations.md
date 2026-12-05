# 03: Hard path — mutation refresh through the store

**What to build:** User mutation refreshes (annotate, Intent verbs, playback, Queue, Drop, and other existing hard refresh call sites) enter ViewSnapshotStore as hard refresh for the same sections they affect today. Soft vs hard intent is explicit on the facade; surface adapters still own DOM remount / focusInside decisions.

**Blocked by:** 02: Soft path — all view-notice sections through the store

**Status:** ready-for-human

- [x] Post-mutation refreshes use hard intake via the store for the sections they already refresh
- [x] Soft (notice) and hard (mutation) paths remain distinguishable to adapters
- [x] Store still does not own DOM; adapters decide remount vs preserve editor
- [x] Contract scans that asserted forced mutation refresh still pass against store-mediated hard intake

## Comments

- Hard path: `refreshViewSectionsHard` → `requestRefresh(..., "hard")`; annotate/playback helpers, Queue, Drop, Regenerate/Fill now/Fill all, Create/Edit/Delete intent, pair complete, delete-artist intents. Batch is per-section (hard wins); flush awaitable and rejects on paint failure. UI chrome `force: true` (filters, form expand) stays direct. Soft companion refreshes without force left as-is. Contracts retargeted; `app.js?v=112`. UI-ACTIONS.md deferred to issue 08.
