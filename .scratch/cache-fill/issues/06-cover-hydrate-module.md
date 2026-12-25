# 06: Cover hydrate module

**What to build:** Cover image bytes still hydrate (peer pull then origin) as today, but ownership is a Cover hydrate module kicked at the end of a Cache fill pass. Origin URL fallback helpers stay where they are. Cache fill no longer owns cover ensure / artist cover hydrate. CONTEXT.md gains a positive Cover hydrate glossary bullet and Cache fill’s “not Cover hydrate” points at it. No ADR unless Event-log covers are later debated.

**Blocked by:** 04 — Fill plan module

**Status:** resolved

- [x] Cover hydrate module owns peer+origin cover ensure / artist covers / pass-end hydrate
- [x] Cache fill pass only kicks Cover hydrate; Metered audio policy stays on Cache fill
- [x] Origin cover URL helpers remain a separate adapter used by Cover hydrate
- [x] CONTEXT.md: positive Cover hydrate bullet; Cache fill bullet tightened
- [x] Cover hydrate behavior covered without regressing fill policy tests

## Comments

- Architecture deepen candidate 2c. Parallel with 05 once 04 is done.
- Resolved 2026-12-25. `dff6d0f` locks pass-end cover pull over the peer wire (written before the move); `e9345fa` moves peer+origin ensure, artist covers, pass-end hydrate and the `coverPath` / `artistCoverPath` kicks into `crates/tunebag-core/src/cover_hydrate.rs`. Cache fill builds it with a Peer meet port and calls `targets` / `hydrate` from the pass. `cargo test -p tunebag-core`: 431 passed, 0 failed.
- Left on Cache fill: the mTLS meet itself (`live_peers`, which `peersSnapshot` reads), `LivePeer`, and the Peer cover route (05).
