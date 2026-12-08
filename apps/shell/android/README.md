# Tunebag Shell — Android SKU flavors (07 full, 08 restricted; dogfood 06 embed)

Two **sku** dimensions share one Dart tree; capability is set at native boot from manifest meta-data `dev.tunebag.origin_fetch`.

| Flavor | `origin_fetch` | `applicationId` |
|--------|----------------|-----------------|
| **full** | on (sideload / open store) | `dev.tunebag.shell` |
| **restricted** | off (Play / App Store safe) | `dev.tunebag.shell.store` |

## Layout

| Piece | Path |
|-------|------|
| Flutter app + flavors + Chaquopy | `app/` (`productFlavors.full`, `restricted`) |
| Device core plugin (Kotlin) | `../macos/TunebagDeviceCore/android/` |
| Dart MediaSession | `../lib/playback/audio_service_media_session_port.dart` |
| Bag directory | `../lib/device_bag_layout.dart` → app documents `.tunebag/<name>/` |

## Build (release APK)

```bash
# From repo root — full SKU (default). Bundle first (lean runtime, no [dev]).
./scripts/bundle_python_android.sh
./scripts/package_apk_android.sh

# Store / restricted SKU (origin_fetch off) — later than dogfood 06
FLAVOR=restricted ./scripts/package_apk_android.sh
```

Requires Flutter SDK, Android SDK, and a prior `./scripts/bundle_python_android.sh` so `dist/python-android-staging/requirements-chaquopy.txt` exists (or set `TUNEBAG_PYTHON_ANDROID_STAGING`).

## Python embed (Chaquopy)

`PythonHostBridge.kt` mirrors macOS `PythonEmbed.mm` → `tunebag.device_shell_host.bridge_*`.

Wired in this tree:

1. `com.chaquo.python` on `app/build.gradle` (plugin version in top-level `android/build.gradle`).
2. Pip installs `requirements-chaquopy.txt` from staging (repo path + frozen runtime deps).
3. `Python.start(AndroidPlatform)` + `bridge_subscribe_notices` for ShellViewHub section-id push.
4. Do **not** finalize Python while the media foreground service may be playing.

Debug signing is used for release buildType (sideload / dogfood). ABI: `arm64-v8a` only.

## Media / permissions

`AndroidManifest.xml` declares:

- `FOREGROUND_SERVICE` + `FOREGROUND_SERVICE_MEDIA_PLAYBACK`
- `audio_service` `AudioService` with `foregroundServiceType="mediaPlayback"`
- Notification channel id `dev.tunebag.playback` (Dart `AudioServiceConfig`)

Bluetooth headset: skip → Tunebag **Skip**; previous → **cushion** (`ShellPlaybackController.mediaSkipPrevious`).

## Smoke (device) — start-core bar (dogfood 06)

Primary acceptance after first full APK:

1. Install `dist/tunebag-shell-android-full.apk` on an arm64 device.
2. Cold start succeeds (no `START_FAILED`); bag identity / device id present.
3. Playlog and Cache surfaces paint from Device core snapshots.
4. Cache tab: `capabilities.origin_fetch == true`.
5. After a mutation (e.g. Rate), section notices refresh the affected surface (not stuck until kill).

### Follow-on (not 06)

- Playlog plays a cached mix; lock-screen / notification / Bluetooth controls; screen off → audio continues.
- Pair via Peers (LAN); no UI listener on `:8787`.

## Restricted flavor smoke

1. Install `dist/tunebag-shell-android-restricted.apk`.
2. Cache tab: `capabilities.origin_fetch == false`; banner shows waiting-for-peer / origin-unavailable (not lone origin).
3. After pairing a **full** Peer on LAN, peer fill and Catalog sync still work (same Dart + Device core paths).
