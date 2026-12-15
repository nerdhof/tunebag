Status: ready-for-agent

# Rust Catalog Queue (front / back)

## Problem Statement

On the Rust Device core, `mixMatchingIntents` and `intentSequenceQueue` are `NotImplemented`. Flutter Catalog hides the Queue menu (`queueAvailable` false). Drop already works via `intentSequenceDrop`; Catalog browse cannot place a Release onto a matching Intent’s Sequence without the Python escape hatch.

## Solution

Port Queue onto Rust behind the Device core API: matching-Intent lookup + front/back place (move if already present) through Sequence fillup (ADR-0012), then unhide Flutter Catalog Queue chrome. Reuse the same Sequence commit spine Drop already uses; no durable Queue Event.

## User Stories

1. As a listener on the Rust Shell, I want Catalog Queue front/back onto a matching Intent so I can reshape upcoming without Play now.
2. As a listener, I want Queue to refuse Rejected Releases and the live current Release of that Intent (use Skip).
3. As a listener, I want the Catalog Queue menu visible once the invokes work.

## Implementation Decisions

- Tracker: this directory; ticket `01`.
- Wire parity with Python / ADR-0012 (`place_in_sequence`, front-while-live = next after current).
- Flutter: flip `queueAvailable` (or equivalent) when both invokes are implemented; keep hover/swipe density later unless dogfood names it.

## Testing Decisions

- Rust invoke / unit tests for match + queue place / refuse cases.
- `invoke_matrix` + README matrix updates.
- Flutter Catalog controller tests for Queue available + verb path.
- Human smoke on packaged macOS Rust host after Sync.

## Out of Scope

- Companion hover/swipe chrome parity
- Intent composer / artistDelete / Explore seed
- Durable Queue Event
