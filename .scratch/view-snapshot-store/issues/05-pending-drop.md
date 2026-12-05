# 05: Pending overlay — Drop (+ remaining sequence mutation greys)

**What to build:** Drop from sequence (and any leftover private pending Sets for sequence mutations) use the same ViewSnapshotStore pending overlay and key shape as annotate. Immediate greying / hide-until-refresh behavior reconciles when confirmed Intent/Cache/Playlog snapshots apply; write failure drops pending.

**Blocked by:** 04: Pending overlay — Rate / Reject / Un-reject

**Status:** ready-for-human

- [x] Drop pending uses `(section, entityId, verb)` (entity may encode intent+release as today)
- [x] No parallel Drop-only pending Set remains as the source of truth
- [x] Pending clears on relevant section snapshot apply; failure drops pending
- [x] Listener-visible Drop greying still works end-to-end

## Comments

- Wired Drop pending through `setDropPending` / `dropDropPending` → store `(section, intentId:mixId, "drop")` on playlog/intents/cache. Removed `pendingSequenceDrops`. `refreshIntentsNow` now `applySection("intents", …)` (soft focusInside still applies; reconcile strips stale `seq-drop-pending`). Success awaits hard refresh (clear via apply); failure drops pending only. Contracts in `tests/test_drop_pending_store.py`; retargeted `test_sequence_drop` UI contract; `app.js?v=115`. UI-ACTIONS.md deferred to issue 08.
