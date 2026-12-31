# 03: Artist listing — SESSION release + `in_catalog`

**What to build:** `artistsSearch` / `artistsListUploads` release FFI SESSION across Origin HTTP (snapshot Catalog Artist URL set under lock → HTTP on Source → join `in_catalog` on the snapshot). No Journal commit; not the sync-finish spine ([shell-startup-latency 02](../../shell-startup-latency/issues/02-session-release-discovery-headline.md) stays Peer rediscovery/headline). Shell Discover drops `_normalizeUrl` membership logic and the `artistsSnapshot` pull used only for inCatalog. CONTEXT Discover already requires core-owned membership.

**Blocked by:** —

**Status:** resolved

- [x] Under SESSION: snapshot normalized Artist URLs + `origin_fetch` gate; release SESSION; Source HTTP; join `in_catalog` against snapshot
- [x] Search hit JSON includes `in_catalog` (and list-uploads path does not regress Catalog writes)
- [x] Shell Discover stops mirroring Rust `normalize_artist_url` for membership and stops pulling full `artistsSnapshot` only for that
- [x] Rust tests lock SESSION release across Origin HTTP (mirror takeover/syncCatalog patterns); Rate/Skip not blocked by in-flight search
- [x] FakeSource / invoke_matrix coverage for `in_catalog` join

## Comments

- Architecture deepen C1. Parallel with 01–02; do **not** fold into startup-latency 02.
- Prefactor pointers: `artists.rs` (`dispatch_search`, `dispatch_list_uploads`); `source/mod.rs`; `ffi.rs` releasing_session patterns; `apps/shell/lib/discover/discover_controller.dart`.
- Stale `in_catalog` if an Artist is added mid-search is acceptable; Add already refreshes Discover.

## Answer

`artists::prepare_listing` snapshots Catalog Artist URLs and the `origin_fetch` gate under SESSION; `OriginListing::run` does Source HTTP without it and stamps membership. No Journal commit. `ffi.rs` routes by `is_origin_listing_method` until ticket 04 folds it into the verb table. Shell Discover reads `inCatalog` from the reply; its URL-normalize mirror and membership `artistsSnapshot` pull are gone. CONTEXT Discover sentence restored from `3a76309` (the text above saying CONTEXT already required it was out of date).

- `2da4a58` feat(discover): core owns in-catalog, listing releases SESSION
- `a1b17aa`, `4a3516f`, `77c85dc` merge `integrate/deepen-play-session` (tickets 01 and 02, then up to `05381e2`) into this branch; no conflicts

Choices and behavior changes:

- Wire key is `inCatalog`, like the other hit fields; the glossary term stays `in_catalog`.
- `artistsListUploads` also replies `inCatalog` (the restored CONTEXT sentence covers both verbs). The Shell does not read it yet.
- Both verbs now refuse in core without `origin_fetch`. `artistsAdd` / `artistsRefresh` are still gated by the Shell only.
- Membership is case-folded, as the Dart mirror was; the Rust normalizer alone is case-sensitive.
- After pasting URLs, the optimistic "in catalog" mark needs an exact URL match; other URL forms are marked by the next search.

**Not delivered by this ticket:** Play / Rate from the Shell still wait behind a slow search. Every native host runs `invoke` on one serial host lane (`hostQueue` / `hostExecutor`), and splitting it is out of scope in the spec. Releasing SESSION only unblocks callers on other threads.

Tests: `cargo test -p tunebag-core` 557 passed, 2 failed, both also failing without this change: `annotate_notices::annotate_verbs_notify_exactly_the_sections_their_events_touch` and `catalog_maintenance::tests::rejected_release_fills_up_before_the_verb_returns` (intermittent). `flutter test test/discover_page_test.dart` 9 passed. Full `flutter test` (run before the merges) has 10 failures with the same names on the untouched base.
