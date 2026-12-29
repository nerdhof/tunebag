Status: ready-for-human

# Rust Device core — artist Discover (platform search)

## Problem Statement

Artists enter the Catalog only by pasting profile URLs (`artistsAdd`). Listeners who know a name but not a URL have no discovery path. `Source` only exposes `list_uploads`; there is no search verb, and Shell has no Discover surface. `docs/LATER.md` deferred “Search … across platforms.”

## Solution

Add remote artist name search across SoundCloud, hearthis.at, Bandcamp, and YouTube: light `ArtistSearchHit` DTOs, an `ArtistSearch` trait separate from listing, sync `artistsSearch` invoke, and a Shell **Discover** nav tab (`Icons.search`) that lists hits and adds via existing `artistsAdd`. Catalog paste-URL stays as fallback.

## User Stories

1. As a listener on a full-SKU bag, I want to type an artist name and see matching profiles from supported platforms so I can Add without hunting for a URL.
2. As a listener, I want platform toggles so I can search one source or all four.
3. As a restricted-SKU listener, I still see Discover but cannot run origin search (Catalog still arrives via Peer Sync).

## Implementation Decisions

- Tracker: this directory; tickets `01`–`06`.
- Do **not** reuse `ArtistListing` (uploads crawl). New `ArtistSearchHit` + `ArtistSearch`.
- `artistsSearch` is sync `{ query, platforms?, limit? }` → `{ ok, hits }`. Cap limit (default 20, max 50). Short search HTTP timeout.
- Fan-out by platform list (empty = all four). One platform failing does not fail the whole query.
- Discover tab after Catalog; accent `ShellAccentRole.catalog`; tab always present; `origin_fetch` false → disabled empty state.
- Add from a hit → `artistsAdd([url])`. Surface ingest `busy` on Discover.
- Bandcamp `platform_id`: subdomain when numeric band id is absent on search results.

## Testing Decisions

- FakeSource search unit tests; invoke_matrix / README row.
- Per-adapter fixture tests after endpoint spike locks parsers.
- Flutter: nav order, originFetch empty state, search → Add → `artistsAdd`, busy snackbar.
- Human smoke: full SKU query each platform → Add; restricted SKU disabled copy.

## Out of Scope

- Local Catalog full-text search
- Intent composer / Explore Intent changes
- Visual redesign / hiding Discover on restricted SKUs
- Origin cookie changes
- `artistsAdd` Rust-side `origin_fetch` refusal (UI gate parity with Catalog)
