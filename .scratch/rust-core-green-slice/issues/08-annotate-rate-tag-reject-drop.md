# 08: Annotate — Rate / Tag / Reject / Un-reject / Drop

**What to build:** Mid-listen curation works on Rust: Rate, Tag, Reject, Un-reject, and Drop append the right Events (Drop trim + fillup, no durable Drop Event), fire section notices, and survive Sync to a Python Peer.

**Blocked by:** 02, 05, 07

**Status:** ready-for-agent

- [ ] Rate / Tag add-remove / Reject / Un-reject invokes append merge-compatible Events
- [ ] Drop updates Sequence via fillup semantics (ADR-0010); no durable Drop Event
- [ ] Catalog maintenance side effects those verbs require (fillup / Cache re-kick as applicable) run
- [ ] Section notices emit for affected sections so ShellViewHub soft-applies
- [ ] After Sync, Python Peer Catalog reflects the curation
- [ ] Bridge tests cover annotate + notice at the Device core API seam
