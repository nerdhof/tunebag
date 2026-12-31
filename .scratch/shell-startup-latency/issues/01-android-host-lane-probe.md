# 01: Android host-lane probe

**What to build:** Instrument Android cold start so we can confirm where the host lane stalls before changing SESSION or boot phasing. Add Stopwatch / queue-wait logs (debug or tagged) around: `prepareYtdlpForOrigin`, `bridgeStart` / `CoreSession::start`, `passiveRediscovery` / `refreshDiscovery`, Shell hub hard seeds (intents / player / playlog), coordinator attach `cacheSnapshot`, and Player `coverPath`. Run one Android full-SKU cold start (or equivalent host-lane timing if device unavailable — document the gap). Resolve with a measured stall pointer in `## Answer` that `02` may rely on.

**Blocked by:** None (can start immediately)

**Status:** ready-for-agent

- [ ] Logs cover yt-dlp prep, bridgeStart, rediscovery/refreshDiscovery, hub hard seeds, attach cacheSnapshot, coverPath
- [ ] One cold-start capture (device or documented substitute) recorded under `## Answer`
- [ ] Stall hypothesis confirmed or revised (discovery-under-SESSION vs attach cache walk vs other)
- [ ] No product behavior change required beyond instrumentation (safe to leave logs behind a debug flag if noisy)

## Comments

- Gate ticket for the graph; unblocks `02`.
- Prefactor pointers: `TunebagDeviceCorePlugin.kt` (`hostExecutor`, `start`, `passiveRediscovery`); `apps/shell/lib/main.dart`; `tunebag_online_coordinator.dart` (`attach`, `_pullFillFromCore`); `player_controller.dart` (`coverPath`).
- Spec: `.scratch/shell-startup-latency/spec.md`.
