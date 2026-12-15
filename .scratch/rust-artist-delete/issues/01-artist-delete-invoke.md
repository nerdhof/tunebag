# 01: artistDelete invoke + Flutter wire

**What to build:** Port sticky `artistDelete` on Rust Device core and expose it from Flutter Catalog.

**Blocked by:** —

**Status:** ready-for-human

- [x] `artistDelete` appends sticky Artist delete; projection strips Intent `artist_ids` / drops artistless Intents
- [x] Catalog maintenance rebuild runs for affected Intents; LocalEffects applied on live apply
- [x] Removed from `NOT_IMPLEMENTED`; README invoke matrix updated
- [x] Flutter Catalog delete affordance calls the invoke (confirm; hub refresh via notices)
- [x] Rust + Flutter automated tests green

## Acceptance

On a Rust-backed Shell: delete an ingested Artist → Artist and their Releases gone from Catalog; Intents that only filtered that artist disappear; Peers Sync the sticky delete. Wrong-id / unknown artist fails closed.

## Comments

- Implemented 2026-12-15: `Listen::delete_artist` (append + File LocalEffects + `commit_rebuild_all` + `request_fill`); Flutter Catalog confirm delete; invoke matrix/README updated.
