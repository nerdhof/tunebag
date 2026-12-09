# 01: Fresh-bag start + origin_fetch ABI + invoke matrix

**What to build:** A Rust-backed Shell can `start` on an empty data directory and get a real Device identity plus empty Event bag (no sqlite seed copy). `capabilities.origin_fetch` follows an explicit start argument (not only env). Unimplemented bridge methods fail loudly; the invoke matrix documents what works.

**Blocked by:** None (can start immediately)

**Status:** resolved

- [x] Fresh `start` creates Device identity (Event-signing + Device TLS material) and empty Event log in the Shell-supplied data dir
- [x] Catalog starts empty (no Explore / default Intent seed)
- [x] `origin_fetch` is passed on start; `capabilities` reflects it (restricted-style false works)
- [x] Existing read-only snapshot invokes still work on the new empty bag
- [x] Unimplemented methods error clearly; invoke / capability matrix is documented for agents
- [x] Bridge / golden tests cover fresh-bag start + origin_fetch (Device core API seam)

## Answer

Fresh `start` on an empty data dir now creates a real Device identity (Ed25519 Event-signing key + P-256 Device TLS cert), an empty Event log, and an empty Catalog snapshot with no Intent seed. `origin_fetch` comes from the start argument, not env, and shows up in `capabilities`. Unimplemented methods fail with `NotImplemented`, and the README invoke matrix is enforced by a test.

Tip: `cf6df6a` (feat(core): fresh-bag start with Device identity and explicit origin_fetch)
Merge: `3e5476a` (merge: rust-core-green-slice ticket 01 fresh-bag start)
