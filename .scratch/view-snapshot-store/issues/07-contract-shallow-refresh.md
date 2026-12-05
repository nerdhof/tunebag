# 07: Contract — remove shallow refresh ownership + retarget remaining scans

**What to build:** The companion no longer has two refresh architectures. Shallow central refresh-as-owner is removed or reduced to a thin delegate into ViewSnapshotStore. Remaining static JS contract tests assert store-mediated soft/hard/pending/patch wiring. Landing stays green with all sections on the store.

**Blocked by:** 03: Hard path — mutation refresh through the store; 04: Pending overlay — Rate / Reject / Un-reject; 05: Pending overlay — Drop (+ remaining sequence mutation greys); 06: Section patch — Cache progress → Playlog cells

**Status:** ready-for-agent

- [ ] No dual user-facing refresh architecture remains for view sections
- [ ] Contract string scans retargeted off legacy-only refresh ownership where they asserted the old path
- [ ] Soft notice, hard mutation, pending annotate/Drop, and Cache patch paths all verified green together
- [ ] Device ViewNoticeBus / SSE behavior unchanged except any naming required by companion wiring tests
