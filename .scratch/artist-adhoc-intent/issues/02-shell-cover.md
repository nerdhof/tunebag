# 02: Catalog artist cover ▶ / enqueue

**What to build:** Artist header cover overlay: ▶ when the artist has ≥1 cached File, else enqueue. Wire create + `playIntent` / `focusIntent` (idle enqueue → play).

**Blocked by:** 01

**Status:** ready-for-human

- [x] CatalogController joins Cache section for per-artist `hasLocal`
- [x] Cover overlay ▶ vs enqueue; ExpansionTile expand stays on the row, not the cover
- [x] Play path: `artistAdhocIntent` + `playIntent`; enqueue while playing/paused: Focus only; idle: play path
- [x] Hard-refresh intents + playlog (+ player when play)
- [x] Widget tests (`test/catalog_artist_adhoc_test.dart`)

## Acceptance

Artist with a cached release shows ▶ and starts playback; artist without shows enqueue and Focuses without clipping the Current; idle enqueue starts play.
