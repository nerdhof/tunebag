# Tunebag Shell — Android SKU flavors (07 full, 08 restricted)

Two **sku** dimensions share one Dart tree; capability is set at native boot from manifest meta-data `dev.tunebag.origin_fetch`.

| Flavor | `origin_fetch` | `applicationId` |
|--------|----------------|-----------------|
| **full** | on (sideload / open store) | `dev.tunebag.shell` |
| **restricted** | off (Play / App Store safe) | `dev.tunebag.shell.store` |

## Layout

| Piece | Path |
|-------|------|
| Flutter app + flavors | `app/` (`productFlavors.full`, `restricted`) |
| Device core plugin (Kotlin) | `../macos/TunebagDeviceCore/android/` |
| Dart MediaSession | `../lib/playback/audio_service_media_session_port.dart` |
| Bag directory | `../lib/device_bag_layout.dart` → app documents `.tunebag/<name>/` |

## Build (release APK)

```bash
# From repo root — full SKU (default)
./scripts/bundle_python_android.sh
./scripts/package_apk_android.sh

# Store / restricted SKU (origin_fetch off)
FLAVOR=restricted ./scripts/package_apk_android.sh
```

Requires Flutter SDK, Android SDK, and **Chaquopy** (or equivalent) wired in `app/build.gradle` to load the staged Python tree from `dist/python-android-staging/`.

## Python embed (open blocker)

`PythonHostBridge.kt` mirrors macOS `PythonEmbed.mm` → `tunebag.device_shell_host.bridge_*`. Until Chaquopy pip install is enabled, `bridge_start` fails with `START_FAILED` — expected in CI; sideload smoke needs embed completed.

Checklist for embed:

1. Apply `com.chaquo.python` plugin to `app/build.gradle`.
2. Point pip at `TUNEBAG_PYTHON_ANDROID_STAGING/site-packages` (or requirements file from bundle script).
3. Hold GIL on platform-channel threads; do not `Py_Finalize` while the media foreground service is playing.

## Media / permissions

`AndroidManifest.xml` declares:

- `FOREGROUND_SERVICE` + `FOREGROUND_SERVICE_MEDIA_PLAYBACK`
- `audio_service` `AudioService` with `foregroundServiceType="mediaPlayback"`
- Notification channel id `dev.tunebag.playback` (Dart `AudioServiceConfig`)

Bluetooth headset: skip → Tunebag **Skip**; previous → **cushion** (`ShellPlaybackController.mediaSkipPrevious`).

## Smoke (device)

1. Install `dist/tunebag-shell-android-full.apk` (after embed wired).
2. `capabilities.origin_fetch == true` on Cache tab.
3. Playlog plays a cached mix; lock-screen controls work; screen off → audio continues.
4. Pair via Peers (LAN); no UI listener on `:8787`.

## Restricted flavor smoke

1. Install `dist/tunebag-shell-android-restricted.apk`.
2. Cache tab: `capabilities.origin_fetch == false`; banner shows waiting-for-peer / origin-unavailable (not lone origin).
3. After pairing a **full** Peer on LAN, peer fill and Catalog sync still work (same Dart + Device core paths).