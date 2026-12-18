Status: ready-for-human

# Artist adhoc Intent (play / enqueue from cover)

## Problem Statement

Catalog artist covers are display-only. Listeners who already have (or will soon have) Files for an artist need a one-tap path to listen without building a durable Intent in the composer. The session should show up in the Intents list while active, then disappear when Focus moves elsewhere.

## Solution

Real Event-log Intents with an `adhoc` flag: artist-filtered, local-device 8h budget (Explore-sized), at most one at a time. Catalog cover shows ▶ when the artist has a complete local File (create + Play intent), otherwise an enqueue affordance (create + Focus only so the Current track finishes; ADR-0017 advance settles onto the Focused Sequence). Idle mesh uses Play intent for enqueue so the user is not stranded.

## User Stories

1. As a listener with a cached release for an artist, I tap ▶ on the artist cover and that artist starts playing under a temporary Intent.
2. As a listener with no local File yet, I tap enqueue on the cover; the current song finishes while Focus moves to the new adhoc Intent and fill warms Releases.
3. As a listener who Focuses or Play-intents another Intent, the adhoc Intent is deleted so the Intents list stays clean.

## Implementation Decisions

- Tracker: this directory; tickets `01`–`03`.
- `Intent.adhoc` on projection + `intent_upserted` / snapshot (default false).
- Dedicated `artistAdhocIntent` invoke: validate artist → delete other adhocs → upsert (name = artist name, `artist_ids`, 8h local, `adhoc: true`) → rebuild + kick fill → return intent id (+ optional `hasLocal`).
- Delete remaining adhocs (except new Focus) from `focusIntent` and `playIntent` when Focus changes.
- Shell: join Cache snapshot for “has local”; cover overlay ▶ vs enqueue; idle enqueue → play path.

## Testing Decisions

- Core: create → Sequence; Focus Explore deletes; Play to other Intent deletes; second artist replaces first; play with local; Focus-only preserves Current/mode.
- Shell: cover glyph from cache join; play vs focus call paths; idle enqueue uses play.

## Out of Scope

- Companion chrome parity
- Promote adhoc → durable
- Multi-artist adhoc
- Zero-hour / locals-only Sequence special case
