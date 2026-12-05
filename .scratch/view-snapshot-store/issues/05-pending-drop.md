# 05: Pending overlay — Drop (+ remaining sequence mutation greys)

**What to build:** Drop from sequence (and any leftover private pending Sets for sequence mutations) use the same ViewSnapshotStore pending overlay and key shape as annotate. Immediate greying / hide-until-refresh behavior reconciles when confirmed Intent/Cache/Playlog snapshots apply; write failure drops pending.

**Blocked by:** 04: Pending overlay — Rate / Reject / Un-reject

**Status:** ready-for-agent

- [ ] Drop pending uses `(section, entityId, verb)` (entity may encode intent+release as today)
- [ ] No parallel Drop-only pending Set remains as the source of truth
- [ ] Pending clears on relevant section snapshot apply; failure drops pending
- [ ] Listener-visible Drop greying still works end-to-end
