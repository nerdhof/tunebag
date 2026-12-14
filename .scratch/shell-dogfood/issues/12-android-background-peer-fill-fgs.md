# 12: Android background peer fill / sync (dataSync FGS)

**What to build:** Keep peer **Catalog sync** and **Cache fill** alive when the phone is backgrounded or locked **without playback** — home packing while listening on another Device. Dedicated `dataSync` foreground service (not `mediaPlayback`).

**Blocked by:** 07, 10 (foreground Sync → fill → play proven)

**Status:** superseded

**Superseded by:** [13-android-peer-online-fgs](13-android-peer-online-fgs.md) (unified peer-online `connectedDevice` FGS).

## Acceptance

- [x] Sync + Fill → Home / lock, **do not play** → peer fill runs in background (SM_G970F 2026-12-13: FGS notif + high MB/s peer download). Confirm files complete / playable when pass finishes.
- [x] FGS notification visible while syncing or `fill_in_progress`; [ ] gone when idle (glance when fill ends).
- [ ] Playing still uses existing `mediaPlayback` AudioService; both may coexist.
- [ ] Cache / `fill_in_progress` stays honest (no stuck forever notification after fill ends).

## Prove (baseline before / with FGS)

On dogfood phone (e.g. SM_G970F full SKU) with laptop Peer up:

1. Foreground: Sync catalog → request Fill (enough unfilled work that fill takes minutes).
2. Immediately Home or lock — **do not play**.
3. After several minutes, reopen: Cache progress / local files / `fill_in_progress`.

Record outcome under Comments. Product seam ships regardless of OEM variance; prove documents baseline.

## Out of scope

WorkManager / deferred jobs; origin download; restricted SKU Play policy audit; iOS; ticket 11 browse-while-killed; process death after force-stop.

## Working notes

- Parked from 07 decisions / 10 follow-ups (2026-12-13).
- Media FGS already in manifest for playback only (`audio_service` / `mediaPlayback`).

## Implementation (agent 2026-12-13)

- Manifest: `FOREGROUND_SERVICE_DATA_SYNC`, `POST_NOTIFICATIONS`, `FillSyncForegroundService` (`dataSync`).
- Dart: `FillSyncFgsCoordinator` starts/stops via `dev.tunebag/fill_sync_fgs`; sync bracketed from PeersController; fill from hub + `cacheSnapshot` poll (soft Cache deferral safe).
- Tests: `apps/shell/test/fill_sync_fgs_coordinator_test.dart`.
- APK: `dist/tunebag-shell-android-full.apk` rebuilt.

## Comments

- **2026-12-13 (agent):** No pre-FGS device session in this chat (no evidence of kill yet per human). Proceeding with `dataSync` FGS per product seam — packing without playback must work across OEMs; prove baseline folds into post-ship accept smoke below.
- **2026-12-13 (agent):** Implementation + unit tests + APK package done. Human: sideload full APK → Sync/Fill → Home without play → confirm fill completes and transfer notification clears when idle.
- **2026-12-13 (human):** SM_G970F — background pack live: transfer notification showing, phone network UI shows high MB/s peer fetch without playback. Remaining: notification clears when fill idles; playable Cache after pass; media FGS coexistence if checked.
- **2026-12-14:** Superseded by ticket **13** — keep process online for inbound nudges after fill idles, not only while transferring.
