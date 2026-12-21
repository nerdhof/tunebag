# 01: mixMatchingIntents + intentSequenceQueue + Flutter unhide

**What to build:** Unblock Catalog Queue on Rust: matching-Intent DTO, Sequence Queue front/back invoke (ADR-0012), then show the Flutter Catalog Queue menu.

**Blocked by:** —

**Status:** ready-for-human

- [x] `mixMatchingIntents` returns Intents that match the Release (tag / artist / platform / reject rules; Python wire parity)
- [x] `intentSequenceQueue` places front or back (move if already in Sequence; fillup; refuse Rejected + live current)
- [x] Both removed from `NOT_IMPLEMENTED`; README invoke matrix updated
- [x] Flutter Catalog shows Queue menu (`queueAvailable` true) and wires front/back → picker → invoke
- [x] Rust + Flutter automated tests green

## Acceptance

On a Rust-backed Shell after Sync: Catalog row → Queue front/back → matching Intent → Release appears in that Intent’s upcoming (Playlog / Intents) without switching playback. Rejected and live-current refuse. Peers see only resulting Sequence/Assignment Events.

## Done (2026-12-15)

- Rust: `sequence::place_in_sequence`, `CatalogView::matching_intents`, `Listen::queue_on_sequence`; invoke + README matrix.
- Flutter: `queueAvailable => true`; fake `matchingIntentsByMix` hook; controller tests.
- Automated: `cargo test -p tunebag-core` (incl. annotate / invoke_matrix / place_in_sequence); `flutter test test/catalog_controller_test.dart`.
- Human smoke on packaged macOS Rust host after Sync remains.

## Comments

- **2026-12-21 (dogfood):** Catalog release ↪ was a silent no-op when `mixMatchingIntents` returned `[]` (Shell returned before opening the picker). Companion already shows "No matching intents". Fix: open Queue dialog empty-state + guard matching-intents failures onto `lastError`; widget/controller tests; Rust regression that artist adhoc appears in matching intents for that artist's Releases only.
