# 05: Catalog query view

**What to build:** Catalog verbs read through a read-only Catalog query view over CatalogState (`intent` / `sequence` / `mix` / holder helpers → `Result` with one shared refusal wording). Position helpers (`held_position_seconds`, `resume_position_seconds`, `bookmark_seconds`) live on that view. Projection `apply` stays a pure Event → Catalog fold. Drop, Queue, Play intent, Previous-restore, annotate, and kin stop indexing maps raw for the common unknown-entity guards.

**Blocked by:** None (can start immediately; parallel to Cache / Listening tracks)

**Status:** resolved

- [x] Catalog query view over `&CatalogState` with intent / sequence / mix / holder lookups returning `Result` + one refusal style
- [x] Position helpers moved onto the view; fold `apply` stays pure and separate
- [x] High-churn verb call sites use the view for the common guards (no behavior change)
- [x] Unit tests lock refusal wording on the view; verb tests keep behavior without raw-index coupling
- [x] No change to SequenceCommitter commit spine or Event shapes (ADR-0010 / ADR-0012 untouched)

## Comments

- Architecture deepen C5. Independent of 01–04.
- Prefactor pointers: repeated `unknown intent` / `unknown mix` guards on Listen verbs; position helpers today beside the fold in projection.

## Answer

`crates/tunebag-core/src/catalog_query.rs` holds `CatalogQuery<'a>` over `&CatalogState`: `intent` / `mix` / `artist` / `sequence` lookups with the existing refusal strings unchanged, the three Playhead position helpers (moved out of `projection.rs`; `apply` untouched) and the `intent_listing_mix` holder lookup. `Listen::query()` is the shortcut for verbs.

Commits:

- `e6f75af` view + position helpers
- `f6446bd` verb guard call sites + holder lookup

Left out on purpose:

- `current_held_by` stays in `sequence_committer`: it needs this Device's transport state (`playing_from`), not only CatalogState.
- The fallback orders in `source_intent` and `resume_listening` differ from `intent_listing_mix` and were not unified.
- `cache_fill` `playable_path` keeps its quoted `'unknown intent {id}'` soft reason (Python parity).

Tests: `cargo test -p tunebag-core --no-fail-fast` gives 443 passed, 1 failed. The failure (`annotate_notices`, `mixRate` also notifies `player`) is identical on the base `c864ac2` before this ticket (437 passed, 1 failed). Clippy is not installed on this toolchain and was not run.
