# 01: SequenceCommitter spine + Catalog maintenance invert

**What to build:** SequenceCommitter owns the Sequence commit spine: `apply_rebuild` / `apply_fillup` (caller already holds the journal) and `commit_rebuild_all` / `commit_fillup_all` / `commit_rebuild_unfilled` (opens hold, applies SequenceProvisioner drafts, prunes when today’s all-sequence commits prune; preserves empty no-op skip and under-lock re-check for unfilled rebuild). Catalog maintenance ports bind to SequenceCommitter instead of DeviceAgent private rebuild/fillup helpers. INTENT_UPSERT still appends the Intent then rebuilds under the same open hold via `apply_rebuild`. CONTEXT names SequenceCommitter beside SequenceProvisioner and Catalog maintenance. SequenceProvisioner stays draft-only. Drop/Queue remain on DeviceAgent for this ticket. Played / Skipped / Reject / sync / upsert / ingest rebuild behavior matches today.

**Blocked by:** None (can start immediately).

**Status:** ready-for-human

- [x] SequenceCommitter module exists with injected ports (journal hold + append, Catalog read, SequenceProvisioner, prune, `request_fill`)
- [x] `apply_*` vs `commit_*` hold discipline is enforced (no nested `hold()`)
- [x] BoundMaintenance / MaintenanceActions call SequenceCommitter for rebuild/fillup/unfilled
- [x] INTENT_UPSERT path uses `apply_rebuild` under the caller’s hold
- [x] CONTEXT glossary documents SequenceCommitter; Catalog maintenance / SequenceProvisioner wording aligned
- [x] Module tests cover apply-vs-commit, rebuild-unfilled no-op and under-lock re-check
- [x] Existing Catalog maintenance and related agent paths stay green without Drop/Queue cutover

## Comments

- Implemented: `src/tunebag/sequence_committer.py` (`SequenceCommitter` + `BoundSequenceCommitterPorts`). DeviceAgent constructs ports; BoundMaintenance binds `apply_rebuild` for INTENT_UPSERT and thin defer/batch envelopes around `commit_*`. Drop/Queue still agent-local (issue 02). Tests: `tests/test_sequence_committer.py`. Full suite: 603 passed; 2 pre-existing last_heard notice failures unrelated to this cut.
