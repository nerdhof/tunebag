# 01: Android host-lane probe

**What to build:** Instrument Android cold start so we can confirm where the host lane stalls before changing SESSION or boot phasing. Add Stopwatch / queue-wait logs (debug or tagged) around: `prepareYtdlpForOrigin`, `bridgeStart` / `CoreSession::start`, `passiveRediscovery` / `refreshDiscovery`, Shell hub hard seeds (intents / player / playlog), coordinator attach `cacheSnapshot`, and Player `coverPath`. Run one Android full-SKU cold start (or equivalent host-lane timing if device unavailable — document the gap). Resolve with a measured stall pointer in `## Answer` that `02` may rely on.

**Blocked by:** None (can start immediately)

**Status:** resolved

- [x] Logs cover yt-dlp prep, bridgeStart, rediscovery/refreshDiscovery, hub hard seeds, attach cacheSnapshot, coverPath
- [x] One cold-start capture (device or documented substitute) recorded under `## Answer`
- [x] Stall hypothesis confirmed or revised (discovery-under-SESSION vs attach cache walk vs other)
- [x] No product behavior change required beyond instrumentation (safe to leave logs behind a debug flag if noisy)

## Comments

- Gate ticket for the graph; unblocks `02`.
- Prefactor pointers: `TunebagDeviceCorePlugin.kt` (`hostExecutor`, `start`, `passiveRediscovery`); `apps/shell/lib/main.dart`; `tunebag_online_coordinator.dart` (`attach`, `_pullFillFromCore`); `player_controller.dart` (`coverPath`).
- Spec: `.scratch/shell-startup-latency/spec.md`.
- Test seams: (a) host-lane timing lines for every lane job plus the yt-dlp / `bridgeStart` steps and NSD browse; (b) silent unless the flag is set. Both tested on `HostLaneTrace` (`./gradlew :tunebag_device_core:testDebugUnitTest`, JDK 17). Flag is `adb shell setprop log.tag.TunebagStartup DEBUG` (an env var cannot be passed to an Android app). No Dart or Rust markers: each listed Shell call crosses the Kotlin lane under its method name.

## Answer

### Capture

Galaxy S10e (SM-G970F, Android 16), full SKU release build of `integrate` + trace, Wi‑Fi, 2026-12-31. Four force-stop cold starts with the screen woken but **keyguard locked**. No Play tap. No Tunebag Shell seen running on the laptop; the phone's trusted Peers and Locators were not inspected.

| Milliseconds | Run 1 (first after install) | Runs 2–4 |
| --- | --- | --- |
| `prepareYtdlpForOrigin` | 75 | 47–68 |
| `bridgeStart` | 2023 | 408–817 |
| Hub seeds (`intentsSnapshot` + `playerState` + `playlog`) | 62 | 30–752 (one `playlog` at 746) |
| Lane idle, last seed → attach `cacheSnapshot` | ~1850 | 1650–2100 |
| Attach `cacheSnapshot` | 152 | 124–153 |
| `refreshDiscovery` (NSD `ads=1`) | 115 | 16–43 |
| First `coverPath` done, since process start | ~5400 | 3670–3800 |

`cacheSupplyHeadline` did not run on cold start (only the Cache tab calls it). Player and thumbnail `coverPath` calls are not told apart; all 26 queue in one burst.

### Stall pointer

- **Measured:** no multi-second stall reproduced. After `start`, the main thing queued jobs wait behind is attach `cacheSnapshot` (~150 ms; `coverPath`, `refreshDiscovery`, `requestFill`). The ~2 s lane-idle gap is outside the host lane; inference, not measured: `main.dart` awaits `productionMediaSessionPort()` / `bindMediaHandlers()` before `onlineFgs.attach()` and `runApp`.
- **Code path, not reproduced:** discovery on a stale Locator. `refreshDiscovery` is one lane job: per ad `GET /api/pairing`, then `follow_discovered` (meet + pull + heal), then a meet per trusted Peer (`pair_session.rs` `refresh_discovery` / `process_browse`, `peer_sync.rs` `follow_discovered`, `cache_fill.rs` `live_peers`; `peer_http.rs` `IO_TIMEOUT` = 10 s). It is queued ~3.5–5 s after process start, when a first Play tap is plausible.
- **Revision that `02` must handle: releasing `SESSION` is not enough.** Android makes every FFI call on the single `hostExecutor` thread (`TunebagDeviceCorePlugin.kt`; macOS likewise on serial `hostQueue`, `TunebagDeviceCorePlugin.swift`). While `refreshDiscovery` runs, a Play invoke waits in that queue and never reaches `SESSION` (`ffi.rs` `tunebag_core_bridge_invoke_json`). The existing `syncCatalog` / peer RPC / takeover releases do not unblock these hosts either. `02`'s "host lane can serve play/Rate/Skip while rediscovery meet is in flight" needs the meet off that thread. Options: (1) the core runs the discovery meet on its own thread and reports through section notices; (2) the hosts gain a second executor for network verbs (spec currently excludes splitting `hostExecutor`).

### Still open

Stale/blackholed Locator, live-Peer and unlocked-screen captures.
