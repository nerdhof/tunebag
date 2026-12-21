Status: resolved

<!-- Agent implementation complete 2026-12-15: automated Rust/Flutter tests green; packaged Shell human smoke remains. -->

# Rust Catalog browse (thin Flutter tab)

## Problem Statement

The Flutter Catalog tab is wired (`CatalogPage` / `CatalogController` / hub `mixes`), but on the default Rust Device core `mixesSnapshot` and `artistsSnapshot` are `NotImplemented`, so the tab errors. Annotate verbs already work once mixes load.

## Solution

Port read-only Catalog browse DTOs (`mixesSnapshot`, `artistsSnapshot`) matching Python wire shape (raw titles, no `display_title`). Keep Queue and Artist mutate verbs `NotImplemented`; hide the Catalog Queue menu in Flutter for this MVP.

## User Stories

1. As a listener on the Rust Shell, I want the Catalog tab to list synced Releases so I can browse and filter without the Python escape hatch.
2. As a listener, I want Rate / Tag / Reject / Un-reject on Catalog rows to keep working after browse loads.
3. As a listener, I do not need Queue or Artist ingest in this pass.

## Implementation Decisions

- Tracker: this directory; single ticket `01`.
- `mixesSnapshot` calls Soft→Hard reject File deletes first (Python parity).
- `artistsSnapshot` is read-only chrome for `_loadChrome` (grouping still uses mix rows).
- Flutter: hide Queue popup until `mixMatchingIntents` / `intentSequenceQueue` land.
- Out of scope: Queue, artist add/refresh/delete, `tagsSuggest`, companion chrome, `display_title`.

## Testing Decisions

- Rust invoke / unit tests for snapshot shapes on an Event-seeded bag.
- `invoke_matrix` + README matrix updates.
- Flutter catalog controller tests remain green (Queue controller method kept; UI hidden).
- Human smoke: open Catalog on packaged macOS Rust host after Sync.

## Out of Scope

- `intentSequenceQueue` / `mixMatchingIntents` / `tagsSuggest`
- Artist ingest / refresh / delete / Explore seed
- Hover/swipe Queue, artist rollup stats, companion layout

## Answer

Rust Catalog browse MVP on Shell; further Catalog verbs tracked elsewhere.
