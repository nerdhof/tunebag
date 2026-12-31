# 03: Artist listing — SESSION release + `in_catalog`

**What to build:** `artistsSearch` / `artistsListUploads` release FFI SESSION across Origin HTTP (snapshot Catalog Artist URL set under lock → HTTP on Source → join `in_catalog` on the snapshot). No Journal commit; not the sync-finish spine ([shell-startup-latency 02](../../shell-startup-latency/issues/02-session-release-discovery-headline.md) stays Peer rediscovery/headline). Shell Discover drops `_normalizeUrl` membership logic and the `artistsSnapshot` pull used only for inCatalog. CONTEXT Discover already requires core-owned membership.

**Blocked by:** —

**Status:** ready-for-agent

- [ ] Under SESSION: snapshot normalized Artist URLs + `origin_fetch` gate; release SESSION; Source HTTP; join `in_catalog` against snapshot
- [ ] Search hit JSON includes `in_catalog` (and list-uploads path does not regress Catalog writes)
- [ ] Shell Discover stops mirroring Rust `normalize_artist_url` for membership and stops pulling full `artistsSnapshot` only for that
- [ ] Rust tests lock SESSION release across Origin HTTP (mirror takeover/syncCatalog patterns); Rate/Skip not blocked by in-flight search
- [ ] FakeSource / invoke_matrix coverage for `in_catalog` join

## Comments

- Architecture deepen C1. Parallel with 01–02; do **not** fold into startup-latency 02.
- Prefactor pointers: `artists.rs` (`dispatch_search`, `dispatch_list_uploads`); `source/mod.rs`; `ffi.rs` releasing_session patterns; `apps/shell/lib/discover/discover_controller.dart`.
- Stale `in_catalog` if an Artist is added mid-search is acceptable; Add already refreshes Discover.
