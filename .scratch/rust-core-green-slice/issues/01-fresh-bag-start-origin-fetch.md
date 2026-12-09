# 01: Fresh-bag start + origin_fetch ABI + invoke matrix

**What to build:** A Rust-backed Shell can `start` on an empty data directory and get a real Device identity plus empty Event bag (no sqlite seed copy). `capabilities.origin_fetch` follows an explicit start argument (not only env). Unimplemented bridge methods fail loudly; the invoke matrix documents what works.

**Blocked by:** None (can start immediately)

**Status:** ready-for-agent

- [ ] Fresh `start` creates Device identity (Event-signing + Device TLS material) and empty Event log in the Shell-supplied data dir
- [ ] Catalog starts empty (no Explore / default Intent seed)
- [ ] `origin_fetch` is passed on start; `capabilities` reflects it (restricted-style false works)
- [ ] Existing read-only snapshot invokes still work on the new empty bag
- [ ] Unimplemented methods error clearly; invoke / capability matrix is documented for agents
- [ ] Bridge / golden tests cover fresh-bag start + origin_fetch (Device core API seam)
