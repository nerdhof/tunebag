# 03: ShellViewHub facade + fake core (soft/hard/pending/patch)

**What to build:** A **ShellViewHub** module the Shell can subscribe to: on section-id push it pulls Device-owned section DTOs; applies **soft** vs **hard** strength; holds pending for Rate / Reject / Un-reject / Drop; supports Cache **patch** without clearing pending; soft + focused editor stays pendingOnly. Fake Device core client drives unit tests. Product tabs need not fully cut over yet.

**Blocked by:** 02 (Device core section-id push)

**Status:** ready-for-agent

- [ ] Soft bus intake refetches and soft-applies without requiring a user mutation
- [ ] Successful mutation path can request hard apply and clears that section’s pending
- [ ] Soft + focused editor does not full-remount (pendingOnly / equivalent)
- [ ] Pending for Rate / Reject / Un-reject / Drop; invoke failure drops that pending
- [ ] Cache patch updates confirmed Cache without clearing pending
- [ ] Facade tests use a fake Device core client (no device required)
