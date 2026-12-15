Status: ready-for-human

# Rust artistDelete

## Problem Statement

Artist listing ingest (`artistsAdd` / `artistsRefresh`) is on Rust, but `artistDelete` remains `NotImplemented`. Projection already understands `ArtistDeleted` (sticky delete, strip Intent `artist_ids`, delete artistless Intents). Flutter / product Catalog cannot remove a mistaken or unwanted Artist on the default Rust host without the Python escape hatch.

## Solution

Implement `artistDelete` on the Device core API: append sticky Artist delete Event(s), run Catalog maintenance (Sequence rebuild as for artist delete), LocalEffects for File/folder cleanup per projection. Flutter Catalog delete affordance when the invoke is live.

## User Stories

1. As a listener, I want to delete an Artist so their Releases leave the Catalog and no longer match Intents.
2. As a Device, I want Intent `artist_ids` stripped and artistless Intents removed so stale filters do not linger.
3. As a Peer, I want the same sticky merge rules Python already applies.

## Implementation Decisions

- Tracker: this directory; ticket `01`.
- Follow CONTEXT sticky Artist delete + maintenance rebuild path (not fillup).
- Flutter: wire delete confirm only when invoke is implemented (no chrome redesign).

## Testing Decisions

- Rust unit / invoke tests: delete removes Artist + Releases; strips Intent artists; deletes artistless Intent.
- `invoke_matrix` + README matrix updates.
- Flutter Catalog delete path test if UI already stubs it.
- Human smoke: add artist → delete → Catalog + Intents reflect sticky remove after notices.

## Out of Scope

- Intent composer / Queue / Explore seed
- Soft-delete or undo window for Artist delete
