# 02: ArtistSearchHit + trait + Fake + artistsSearch invoke

**What to build:** DTO, `ArtistSearch` trait, Fake hits, Composite fan-out, sync `artistsSearch` invoke + README matrix row.

**Blocked by:** 01

**Status:** resolved

- [x] `ArtistSearchHit` in source models
- [x] `ArtistSearch` via `Source::search_artists` / `search_artists_on`; FakeSource search map
- [x] Composite fan-out by platforms (empty = all); per-platform errors do not abort others
- [x] `artistsSearch` invoke: trim empty query refuse; limit default 20 max 50
- [x] README invoke matrix + `invoke_matrix` NEEDS_ARGS row
- [x] Unit tests (Fake + invoke)

## Acceptance

`artistsSearch` with Fake returns hits JSON; empty query refused; matrix marks implemented.
