Status: resolved

# Artist platform image + stored fallback cover

## Problem Statement

Catalog artist rows pick a header cover at runtime by scanning that artist’s Releases (`pickArtistCoverMix`: played, then newest). Platform artist avatars are already present in ingest payloads but discarded. Tab switch pays for cover selection over mixes, and there is no durable artist image on the Artist row.

## Solution

Parse an optional platform `image_url` into `ArtistListing`. Persist `image_url` on `Artist` via `artist_added` / new `artist_updated`. On add/refresh, resolve URL as: listing avatar if present, else latest mix `cover_url` for that artist (`release_year` desc, then id). Fetch bytes to `covers/<artist_id>`. Shell header uses only `artistsSnapshot.has_image` + `artistCoverPath` — no mix scan for covers.

## User Stories

1. As a listener, I want the Catalog artist row to show the platform artist image when the source provides one.
2. As a listener, when there is no platform image, I want a stable latest-album cover stored on refresh so the header does not recompute from mixes.
3. As a listener, Refresh one / Refresh all should refresh that stored artist image.

## Implementation Decisions

- Tracker: this directory; tickets 01–04.
- Optional `image_url` on Artist / ArtistListing; `ArtistUpdated` event for refresh updates.
- Fallback selection runs in Device core on add/refresh only (not in Shell).
- Local bytes share the release cover directory keyed by artist id.
- Python parity for listing parse + events (escape-hatch host).

## Testing Decisions

- Adapter unit/fixture tests for `image_url` where practical.
- Projection + ingest tests for resolve / `artist_updated`.
- Shell controller/widget tests: header uses artist path; no `pickArtistCoverMix`.

## Out of Scope

- Virtualizing release covers inside an expanded artist
- CoverThumb retry when background ensure finishes
- Intent cover stacks / chrome polish
