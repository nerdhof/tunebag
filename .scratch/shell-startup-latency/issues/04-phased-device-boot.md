# 04: Phased Device boot (cold-ready vs warm)

**What to build:** `CoreSession::start` / Android `bridgeStart` returns at **cold-ready**: Bag + CatalogJournal boot + Peer listener (Shell still applies library prefs after start as today). No new Shell polling verb — start success means cold-ready. **Warm** continues on the host lane after start OK: `migrate_legacy_blobs`, `reconcile_cache_presence` under Journal `hold()`, yt-dlp `prepareYtdlpForOrigin` (move off pre-`bridgeStart`), discovery meet. Add Device **cold-ready** / **warm** boot wording to CONTEXT.md.

**Blocked by:** 03

**Status:** claimed

- [x] `start` / `bridgeStart` returns at cold-ready before migrate / presence / yt-dlp
- [x] Warm: migrate, presence reconcile under `hold()`, yt-dlp prep, discovery
- [x] `prepareYtdlpForOrigin` no longer blocks pre-`bridgeStart` on the critical path
- [x] Restricted SKU unchanged (`origin_fetch` false skips yt-dlp)
- [x] Tests: start returns before warm side effects; presence batched under hold
- [x] CONTEXT: cold-ready / warm boot

## Comments

- ADR-0001/0008: Catalog still boots via disposable snapshot / Event-log replay; no third source of truth.
- Prefactor pointers: `crates/tunebag-core/src/session.rs`, `cache_fill.rs` (`migrate_legacy_blobs`, `reconcile_cache_presence`), `journal.rs` (`hold`), `TunebagDeviceCorePlugin.kt` (`start`, `prepareYtdlpForOrigin`), `YtdlpAndroidEngine.kt`.
- Spec: `.scratch/shell-startup-latency/spec.md`.

## Answer

_Draft: ticket stays `claimed` until the merger resolves it._

`CoreSession::start` / `bridgeStart` now returns at cold-ready (bag, CatalogJournal, Peer listener, default Intent seed). A new host-only invoke, `warmBoot`, does `migrate_legacy_blobs`, `reconcile_cache_presence` under one Journal `hold()`, then the origin cookies publish. Android, macOS, Linux and Windows hosts answer `start`, then run warm boot on the same lane, then discovery. Android prepares yt-dlp between the two (full SKU only; `PhasedStart.kt`). Cookies publish had to move with it, since it reads the yt-dlp environment. Glossary terms added to `CONTEXT.md`.

### Read before counting on a latency win

- **This phasing does not by itself shorten time to interactive-ready.** The host lane is FIFO and warm boot holds it right after `start`, so the Shell's next call (library prefs) waits for it. `start` returns earlier; the calls behind it do not. This follows the ticket ("on the host lane"). It also keeps the old order: migrate still runs before `setMusicDir` and before any Shell verb.
- Ticket `01` measured yt-dlp prep at 47-75 ms. Migrate and presence reconcile were not measured separately from `bridgeStart`. The new `warmBoot` trace line on Android gives that number.
- If it matters, the options are a core-owned thread for migrate / presence (as `02` did for discovery), or running warm boot after interactive-ready. Both need a decision on ordering against `setMusicDir` and the first Cache fill.

### Behavior to know about

- Android: yt-dlp prep now runs while the Peer listener is up. A Peer ingest in that window can kick a Cache fill before `TUNEBAG_YTDLP*` is set, so an origin download in that pass would fail. `Os.setenv` also now runs with core threads alive.
- A `warmBoot` failure is only logged: `start` has already succeeded.

### Verification

- `tests/phased_boot.rs` (start leaves legacy blobs and presence alone; `warmBoot` does both, once), a unit test in `session.rs` (three announces, one snapshot write), `PhasedStartTest.kt` (order, restricted SKU, failed start). `cache_presence.rs` boot tests now call `warmBoot`.
- `cargo test -p tunebag-core`: two failures, both also seen before this change (`annotate_notices::annotate_verbs_notify_exactly_the_sections_their_events_touch`, `catalog_maintenance::tests::rejected_release_fills_up_before_the_verb_returns`).
- `testDebugUnitTest`: 8/8. Swift plugin sources type-check against `FlutterMacOS`.
- `pytest tests`: 42 pass, 1 fails: `test_android_media_session_port_and_main_wiring` expects `AudioServiceMediaSessionPort` in `main.dart`, which ticket `03` moved. Not changed here.
- Not run: Linux / Windows C++ compile, any device or desktop launch.
