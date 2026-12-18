Status: resolved

# Rust Device core — artist add / refresh (listing ingest)

## Problem Statement

On the default Rust Device core, `artistsAdd` and `artistsRefresh` are `NotImplemented`. Flutter Catalog refresh buttons fail; there is no Add-artists paste UI. Python already lists uploads via CompositeSource and writes catalog rows only. Lone Rust bags cannot grow the Catalog without `TUNEBAG_CORE_BACKEND=python`.

## Solution

Port Python artist listing ingest into `tunebag-core`: FakeSource + four-platform `list_uploads` (SoundCloud, hearthis, Bandcamp, YouTube), `artistsAdd` / `artistsRefresh` Event append + maintenance kick, cover HTTP on ingest, and Flutter Catalog paste-URLs UI. `artistDelete` and Activity notes stay out of scope.

## User Stories

1. As a listener on a full-SKU Rust bag, I want to paste artist URLs so their uploads become Catalog Releases without the Python escape hatch.
2. As a listener, I want Refresh one / Refresh all to pull new uploads for known artists.
3. As a listener, I want cover thumbs to appear after add/refresh when the listing exposes a cover URL.

## Implementation Decisions

- Tracker: this directory; tickets 01–07 in dependency order.
- Bridge defaults: `minDurationSeconds` omitted → **600** (Python `device_shell_host` parity); agent filter default remains 20 minutes when callers pass that.
- Injectable `Source` with FakeSource in tests; live CompositeSource when `origin_fetch` true.
- Covers via HTTP into `ReleaseCache` after catalog write (outside ingest lock).
- Flutter Add gated on `originFetch` like Refresh.

## Testing Decisions

- FakeSource unit tests mirroring key Python add/refresh cases.
- Adapter parse/unit tests with fixtures where practical.
- `invoke_matrix` / `fresh_bag` / README matrix updates.
- Flutter controller + widget tests for add/refresh.
- Human smoke on packaged macOS Rust host.

## Out of Scope

- `artistDelete`
- Activity `note` / `activitySnapshot`
- Intent composer chrome / Queue verbs
- Replacing yt-dlp for YouTube/SoundCloud audio fetch

## Comments

- **2026-12-15 (human):** Done and tested on real Devices. Follow-on delete lives in [`.scratch/rust-artist-delete/`](../rust-artist-delete/).
