# 05: Catalog query view

**What to build:** Catalog verbs read through a read-only Catalog query view over CatalogState (`intent` / `sequence` / `mix` / holder helpers → `Result` with one shared refusal wording). Position helpers (`held_position_seconds`, `resume_position_seconds`, `bookmark_seconds`) live on that view. Projection `apply` stays a pure Event → Catalog fold. Drop, Queue, Play intent, Previous-restore, annotate, and kin stop indexing maps raw for the common unknown-entity guards.

**Blocked by:** None (can start immediately; parallel to Cache / Listening tracks)

**Status:** ready-for-agent

- [ ] Catalog query view over `&CatalogState` with intent / sequence / mix / holder lookups returning `Result` + one refusal style
- [ ] Position helpers moved onto the view; fold `apply` stays pure and separate
- [ ] High-churn verb call sites use the view for the common guards (no behavior change)
- [ ] Unit tests lock refusal wording on the view; verb tests keep behavior without raw-index coupling
- [ ] No change to SequenceCommitter commit spine or Event shapes (ADR-0010 / ADR-0012 untouched)

## Comments

- Architecture deepen C5. Independent of 01–04.
- Prefactor pointers: repeated `unknown intent` / `unknown mix` guards on Listen verbs; position helpers today beside the fold in projection.
