# 02: Fill pass executor + mix-id dedupe

**What to build:** The fill pass runs through a Fill pass executor that consumes Fill plan actions (slots, reap, spawn) and calls Release Cache `ensure_complete`. A Release assigned to two Intents gets at most one worker in a given pass iteration (fixes the deferral noted on cache-fill ticket 04). Fill plan stays pure; Cache fill still owns coalesce, `request_fill`, Metered, and kick entrypoints. Product fill behavior under Metered / Fill now / Fill all / preferred-origin is unchanged aside from the dedupe fix.

**Blocked by:** 01 — Release Cache owns File acquisition

**Status:** resolved

- [x] Fill pass executor module owns slots, reap, spawn, and mix-id dedupe before spawn
- [x] Executor consumes Fill plan actions and calls Release Cache `ensure_complete` (not inline File-making)
- [x] Dual-Intent assignment: one worker per mix id per iteration (locked by a test)
- [x] Fill plan pure unit tests untouched; executor tests use fake ensure + plan fixtures
- [x] Cache fill coalesce / overrides / presence / Cover hydrate kick behavior unchanged

## Comments

- Architecture deepen C2. Owns the dual-Intent double-spawn deferred from [`.scratch/cache-fill/issues/04-fill-plan-module.md`](../../cache-fill/issues/04-fill-plan-module.md).
- Prefactor pointers: Cache fill `pass`, `FillSlots`, `DownloadJob`, reap loop; `fill_plan.rs` stays.

## Answer

The Fill pass executor (`crates/tunebag-core/src/cache_fill/fill_pass.rs`) owns worker slots, reap, spawn and mix-id dedupe behind a `FillDriver` port (`stopping` / `plan` / `ensure` / `finished`). Cache fill's `PassDriver` implements it; `ensure` reaches `ReleaseCache::ensure_complete`. `FillSlots` and `DownloadJob` are gone: the slots in use are the jobs in flight. `fill_plan.rs` is untouched.

- `df72123` refactor(cache-fill): run the fill pass through an executor, one worker per Release
- `173f181` merge of `integrate/architectural-consistency` (ticket 03)

Dedupe is per pass iteration, not per pass. If the Release is still missing after the worker ends, the second Intent gets its own, later attempt, so its Fill now / Metered allowance is not lost.

Consequences of having one worker, handled here:

- A fill stays wanted while any Intent assigns the Release (the gate used to check only the worker's Intent).
- Peers waiting under either Intent are nudged, each once.

Known edge, not handled: the Metered-on cancel judges an origin download by the worker's Intent only. If only the second Intent allows it, the download is cancelled and restarted under that Intent.

`cargo test -p tunebag-core` after the merge: 478 passed, 1 failed (`annotate_notices`, known from ticket 01). `cancel_honors_stdout_progress_lines` failed on timing in the pre-change baseline runs and passed afterwards. Clippy is not installed on this toolchain and was not run.
