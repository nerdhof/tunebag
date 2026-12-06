# 02: Drop + Queue on SequenceCommitter

**What to build:** SequenceCommitter owns Drop and Queue end-to-end: validate (including refuse live current, Rejected, non-matching, unknown Intent/Sequence), trim or `place_in_sequence` (Queue front-after-current when that Intent is live), then the commit spine (hold → fillup drafts → prune → async `request_fill`). DeviceAgent Drop/Queue verbs only wrap defer-auto-sync + view-notice batch then call SequenceCommitter. Peers still see only SEQUENCE_BUILT / ASSIGNMENT Events (ADR-0010 / ADR-0012). Companion HTTP Drop/Queue and error classes match today.

**Blocked by:** 01 (SequenceCommitter spine + Catalog maintenance invert).

**Status:** ready-for-human

- [x] Drop and Queue live on SequenceCommitter with the same refusals and place/trim semantics as today
- [x] DeviceAgent Drop/Queue are thin facades (defer + batch → SequenceCommitter)
- [x] Module tests lock refuse-live-current, Queue front-after-current, move-when-present, Rejected/non-matching errors, and prune + `request_fill` after commit
- [x] Existing Drop/Queue agent and HTTP tests stay green as routing / contract proof
- [x] No durable Drop or Queue Events

## Comments

- Implemented: `SequenceCommitter.drop_from_sequence` / `queue_on_sequence` with `live_current_mix_id` port; `apply_fillup(..., current=)`. DeviceAgent facades are defer + view-batch only. Module tests in `tests/test_sequence_committer.py`. Drop/Queue agent+HTTP suites green. Full suite: 619 passed; 3 pre-existing failures (last_heard notices ×2, unreject soft file) unrelated to this cut.
