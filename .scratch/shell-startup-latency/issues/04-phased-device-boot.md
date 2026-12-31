# 04: Phased Device boot (cold-ready vs warm)

**What to build:** `CoreSession::start` / Android `bridgeStart` returns at **cold-ready**: Bag + CatalogJournal boot + Peer listener (Shell still applies library prefs after start as today). No new Shell polling verb — start success means cold-ready. **Warm** continues on the host lane after start OK: `migrate_legacy_blobs`, `reconcile_cache_presence` under Journal `hold()`, yt-dlp `prepareYtdlpForOrigin` (move off pre-`bridgeStart`), discovery meet. Add Device **cold-ready** / **warm** boot wording to CONTEXT.md.

**Blocked by:** 03

**Status:** resolved

- [x] `start` / `bridgeStart` returns at cold-ready before presence / yt-dlp (migrate stays cold, see Answer)
- [x] Warm: presence reconcile under `hold()`, yt-dlp prep, discovery (off the host lane; migrate moved to cold)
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

**Correction (2026-12-31):** the first draft ran a blocking `warmBoot` on the host lane right after `start`. The lane is FIFO, so the Shell's next call still waited and interactive-ready did not improve. This replaces it. Where it differs from the ticket text and spec ("warm on the host lane", "warm = migrate, ..."), this Answer is current.

- **Cold-ready** (`CoreSession::start` / `bridgeStart`): bag, CatalogJournal, Peer listener, default Intent seed, and legacy `blobs/` migration when the bag still has any. Migrate is cold so `setMusicDir` cannot race it.
- **Warm:** the host-only `warmBoot` invoke returns at once. Presence reconcile runs on a core `tunebag-warm` thread; the origin cookies publish keeps its own core thread.
- Presence walks the disk without the Journal lock or a long music-index lock, then appends under one Journal `hold()`. A session stopped mid-walk appends nothing.
- **Android:** `start` is answered, then yt-dlp prep runs on its own single thread (full SKU only), then `warmBoot` and discovery are kicked. Restricted SKU kicks them at once. No second invoke lane.
- macOS / Linux / Windows: answer `start`, call `warmBoot` (prompt), then discovery.

### Behavior to know about

- The appends still hold the Journal. Normally there is nothing to announce; a bag with many never-announced Files would make Journal-reading invokes wait once.
- Presence reconcile no longer finishes before the first Cache fill. It re-checks each File under the Journal before announcing.
- If the Shell changes the music root while the walk runs, a File in mid-move can be missed until the next boot.
- Android: a fill that starts before yt-dlp prep ends (the Shell's `requestFill`, or one kicked by a Peer ingest) would fail its origin downloads until a later pass. Discovery waits for prep. Prep took 47-75 ms in ticket `01`; a fresh Python unzip was not measured and would widen the window.
- Android: `Os.setenv` now runs while other threads may call `getenv`.
- A `warmBoot` failure is only logged; a failed reconcile goes to Activity.

### Verification

- `session.rs` unit tests: invokes (reads, `setMusicDir`, `mixRate`) complete while the presence walk hangs; three announces make one snapshot write; a stopped session appends nothing. The in-flight test failed first against the blocking `warmBoot`, then against a background walk that still held the Journal.
- `tests/phased_boot.rs`, `tests/cache_presence.rs`, `PhasedStartTest.kt` (start job ends without waiting for yt-dlp; restricted SKU; failed start).
- `cargo test -p tunebag-core`: three failures, each also seen before this ticket (`annotate_notices` every run; `rejected_release_fills_up_before_the_verb_returns` and `skip_is_an_immediate_sticky_skipped...` intermittent).
- `testDebugUnitTest`: 8/8. Swift plugin sources type-check against `FlutterMacOS`.
- `pytest tests`: 42 pass, 1 fails: `test_android_media_session_port_and_main_wiring` expects `AudioServiceMediaSessionPort` in `main.dart`, which ticket `03` moved. Not changed here.
- Not run: Linux / Windows C++ compile, any device or desktop launch, any timing.
