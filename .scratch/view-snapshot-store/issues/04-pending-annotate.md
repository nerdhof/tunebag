# 04: Pending overlay — Rate / Reject / Un-reject

**What to build:** Annotate immediate feedback (Rate, Reject, Un-reject) uses the ViewSnapshotStore pending overlay keyed by `(section, entityId, verb)`. Pending clears when the section’s confirmed snapshot applies; write failure drops pending and surfaces the usual player-notice error. Catalog browse, Playlog, and Player annotate kits consume merged confirmed+pending view state.

**Blocked by:** 03: Hard path — mutation refresh through the store

**Status:** ready-for-agent

- [ ] Rate / Reject / Un-reject set pending through the store before or as the write starts
- [ ] Pending clears on confirmed section snapshot apply for the affected section(s)
- [ ] Failed write drops that pending entry; player-notice (or existing error chrome) still reports the failure
- [ ] Annotate kits no longer own a parallel long-term pending model for these verbs outside the store
