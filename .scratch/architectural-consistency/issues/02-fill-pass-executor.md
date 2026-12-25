# 02: Fill pass executor + mix-id dedupe

**What to build:** The fill pass runs through a Fill pass executor that consumes Fill plan actions (slots, reap, spawn) and calls Release Cache `ensure_complete`. A Release assigned to two Intents gets at most one worker in a given pass iteration (fixes the deferral noted on cache-fill ticket 04). Fill plan stays pure; Cache fill still owns coalesce, `request_fill`, Metered, and kick entrypoints. Product fill behavior under Metered / Fill now / Fill all / preferred-origin is unchanged aside from the dedupe fix.

**Blocked by:** 01 — Release Cache owns File acquisition

**Status:** ready-for-agent

- [ ] Fill pass executor module owns slots, reap, spawn, and mix-id dedupe before spawn
- [ ] Executor consumes Fill plan actions and calls Release Cache `ensure_complete` (not inline File-making)
- [ ] Dual-Intent assignment: one worker per mix id per iteration (locked by a test)
- [ ] Fill plan pure unit tests untouched; executor tests use fake ensure + plan fixtures
- [ ] Cache fill coalesce / overrides / presence / Cover hydrate kick behavior unchanged

## Comments

- Architecture deepen C2. Owns the dual-Intent double-spawn deferred from [`.scratch/cache-fill/issues/04-fill-plan-module.md`](../../cache-fill/issues/04-fill-plan-module.md).
- Prefactor pointers: Cache fill `pass`, `FillSlots`, `DownloadJob`, reap loop; `fill_plan.rs` stays.
