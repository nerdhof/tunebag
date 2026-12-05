# 04: Pending overlay — Rate / Reject / Un-reject

**What to build:** Annotate immediate feedback (Rate, Reject, Un-reject) uses the ViewSnapshotStore pending overlay keyed by `(section, entityId, verb)`. Pending clears when the section’s confirmed snapshot applies; write failure drops pending and surfaces the usual player-notice error. Catalog browse, Playlog, and Player annotate kits consume merged confirmed+pending view state.

**Blocked by:** 03: Hard path — mutation refresh through the store

**Status:** ready-for-human

- [x] Rate / Reject / Un-reject set pending through the store before or as the write starts
- [x] Pending clears on confirmed section snapshot apply for the affected section(s)
- [x] Failed write drops that pending entry; player-notice (or existing error chrome) still reports the failure
- [x] Annotate kits no longer own a parallel long-term pending model for these verbs outside the store

## Comments

- Wired annotate pending through `setAnnotatePending` / `dropAnnotatePending` → store `(section, mixId, verb)` on mixes/playlog/player. Removed `pendingRejects` / `pendingUnrejects`. `refreshMixesNow` / `refreshPlaylogNow` / `refreshPlayerNow` call `applySection` (soft focusInside still applies; reconcile strips stale row chrome). Rate/Reject/Un-reject await hard refresh after successful write; failure drops pending only. Contracts in `tests/test_annotate_pending_store.py`; `app.js?v=114`. UI-ACTIONS.md deferred to issue 08. Drop stays on issue 05.
