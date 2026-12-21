Status: resolved

<!-- Agent implementation complete 2026-12-15: automated Rust/Python/Flutter tests green; packaged Shell human smoke remains. -->

# Flutter Intents assignment + Rust ports

## Problem Statement

The Flutter Intents tab is thin: it shows `Hours: N` (a count) and never exposes device-hours add/edit/remove or assignment coverage (`device: 48:00 (30→49:10)`). On the default Rust Device core, `intentsSnapshot` / Intent CRUD / `intentSetHours` / `intentSequence` / `intentRefreshSequence` are still `NotImplemented`, so the tab errors on the packaged macOS/Android Shell.

## Solution

Assignment-first: keep today’s thin Intent list verbs; add per-device hours UI + coverage labels. Port the needed Rust Device-core read/write invokes (plus expiry sweep). Add additive `coverage` and `devices` on `intentsSnapshot` (Python parity for the escape hatch). Wire `expiresAt` through the Dart channel.

## User Stories

1. As a listener on the Rust Shell, I want the Intents tab to list Intents after Sync so I can see plans without the Python escape hatch.
2. As a listener, I want to add / edit / remove device hours (with optional expiry) so Assignment budgets match how I pack.
3. As a listener, I want each hours row to show coverage (`name: H:MM (count→duration)`) so I know what prefix each Device owns.
4. As a listener, I want Regenerate and expanded Shared sequence Drop to keep working on Rust.

## Implementation Decisions

- Tracker: this directory; tickets 01–04 in dependency order (reads → writes → Python DTO → Flutter UI).
- Additive `coverage` + `devices` on `intentsSnapshot` (not N `intentSequence` fetches for collapsed rows).
- Expiry in slice: Dart `expiresAt` + Rust `apply_expired_hours`.
- Out of scope: Intent composer filters, companion chrome parity, Catalog/Artist verbs, origin-fetch.

## Testing Decisions

- Rust invoke / unit tests for snapshot shape, setHours, remove hours, expiry sweep, regenerate.
- Flutter controller/widget tests for coverage labels and hours mutations.
- Human smoke on packaged Rust Shell after Sync.

## Out of Scope

- Tags / artists / platforms / rating-chance composer.
- Cover stacks, dense table chrome, hover/swipe.
- `intentSequenceQueue` / `mixMatchingIntents` (Catalog).

## Answer

Intents assignment display + device hours/coverage usable on Shell/Rust (agent complete 2026-12-15).
