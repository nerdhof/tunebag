# 13: Android unified peer-online FGS (connectedDevice)

**What to build:** One **Tunebag on Wi‑Fi** foreground service that keeps the Peer HTTPS listener alive on **unmetered Wi‑Fi** after Shell open (inbound laptop `POST /api/sync` nudges + fill), replacing ticket 12’s fill-only `dataSync` FGS. Notification **Exit** (not Stop) ends the FGS until next app open.

**Blocked by:** 12 (fill-only FGS proven mid-pack)

**Status:** ready-for-human

## Acceptance

- [ ] Unmetered Wi‑Fi + open Shell → ongoing online notif (no paired-Peer gate).
- [ ] Home without playing; laptop Sequence/assignment + nudge → phone pull + fill (notif / network).
- [ ] Notif **Exit** → FGS gone; nudges unreliable until reopen.
- [ ] Lose Wi‑Fi / become metered → FGS tears down.
- [ ] Sync/fill only change notif text; mediaPlayback unchanged.
- [x] Boot start deferred (needs headless core); open once after reboot.

## Out of scope

Boot/headless engine; phone-initiated periodic Sync; paired-Peer presence gate; Play store justification; iOS.

## Working notes

- Supersedes fill-gated ticket 12 seam; keep 12 history for mid-pack proof.
- FGS type: `connectedDevice` (LAN Peer); unmetered Wi‑Fi via ConnectivityManager, not Device-core `isMetered`.

## Implementation (agent 2026-12-14)

- Replaced `FillSyncForegroundService` with `TunebagOnlineService` (`connectedDevice`); notif **Exit**.
- Dart: `TunebagOnlineCoordinator` — online while unmetered Wi‑Fi unless user Exit; sync/fill = notif text only.
- Tests: `apps/shell/test/tunebag_online_coordinator_test.dart`.
- APK: `dist/tunebag-shell-android-full.apk` rebuilt (sideload when device attached).

## Comments

- **2026-12-14 (agent):** Implementation + unit tests + APK package done; sideloaded to SM_G970F. Human smoke: open on unmetered Wi‑Fi → online notif; Home → laptop nudge/fill; Exit; leave Wi‑Fi.
- **2026-12-14 (fix):** Cold start crashed — `MethodChannel.invokeMethod` from ConnectivityThread in `pushUnmeteredWifi`. Posted to main Handler; rebuilt + reinstalled; launch no longer FATAL.
- **2026-12-14 (agent):** Notif detail enrichment — idle `N/M peers online` (live meet status, not last-meet time); sync `Syncing catalog with {name}`; fill mix title + % / progress bar.
