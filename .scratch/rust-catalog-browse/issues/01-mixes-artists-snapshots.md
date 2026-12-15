# 01: mixesSnapshot + artistsSnapshot + Flutter Queue hide

**What to build:** Unblock the Flutter Catalog tab on Rust with read-only browse DTOs; hide Queue chrome until Sequence queue verbs exist.

**Blocked by:** —

**Status:** resolved

- [x] `mixesSnapshot` returns Python `mix_row` fields (raw title; `has_cover` = local cover or Catalog `cover_url`)
- [x] `artistsSnapshot` returns `{ artists: [{ id, name, url, platform, mixes, rejected_mixes }] }`
- [x] Both removed from `NOT_IMPLEMENTED`; README invoke matrix updated
- [x] Flutter Catalog hides Queue menu
- [x] Rust + Flutter automated tests green

## Acceptance

Catalog tab lists synced Releases on macOS Rust host; annotate live-updates via hub `mixes` notices. Queue menu absent. Artist mutate / Queue invokes still `NotImplemented`.

## Answer

Ported `mixesSnapshot` / `artistsSnapshot` in `crates/tunebag-core/src/catalog_browse.rs` (wired via `CacheFill` + `invoke.rs`). Flutter `CatalogController.queueAvailable` is false so the Queue popup is hidden. Automated: `cargo test --test catalog_browse --test invoke_matrix`, `flutter test test/catalog_controller_test.dart`. Human smoke on packaged macOS Rust host after Sync remains.
