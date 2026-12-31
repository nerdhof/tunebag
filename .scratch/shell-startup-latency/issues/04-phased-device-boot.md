# 04: Phased Device boot (cold-ready vs warm)

**What to build:** `CoreSession::start` / Android `bridgeStart` returns at **cold-ready**: Bag + CatalogJournal boot + Peer listener (Shell still applies library prefs after start as today). No new Shell polling verb — start success means cold-ready. **Warm** continues on the host lane after start OK: `migrate_legacy_blobs`, `reconcile_cache_presence` under Journal `hold()`, yt-dlp `prepareYtdlpForOrigin` (move off pre-`bridgeStart`), discovery meet. Add Device **cold-ready** / **warm** boot wording to CONTEXT.md.

**Blocked by:** 03

**Status:** ready-for-agent

- [ ] `start` / `bridgeStart` returns at cold-ready before migrate / presence / yt-dlp
- [ ] Warm: migrate, presence reconcile under `hold()`, yt-dlp prep, discovery
- [ ] `prepareYtdlpForOrigin` no longer blocks pre-`bridgeStart` on the critical path
- [ ] Restricted SKU unchanged (`origin_fetch` false skips yt-dlp)
- [ ] Tests: start returns before warm side effects; presence batched under hold
- [ ] CONTEXT: cold-ready / warm boot

## Comments

- ADR-0001/0008: Catalog still boots via disposable snapshot / Event-log replay; no third source of truth.
- Prefactor pointers: `crates/tunebag-core/src/session.rs`, `cache_fill.rs` (`migrate_legacy_blobs`, `reconcile_cache_presence`), `journal.rs` (`hold`), `TunebagDeviceCorePlugin.kt` (`start`, `prepareYtdlpForOrigin`), `YtdlpAndroidEngine.kt`.
- Spec: `.scratch/shell-startup-latency/spec.md`.
