# Tunebag Shell — Android SKU flavors (07 full, 08 restricted)

Two **sku** dimensions share one Dart tree; capability is set at native boot from manifest meta-data `dev.tunebag.origin_fetch`.

**Product phone path:** Device core on Android is **`tunebag-core` (Rust)** behind the Device core API — green slice [08](../../../.scratch/shell-dogfood/issues/08-rust-core-green-slice.md) / [ADR-0014](../../../docs/adr/0014-rust-device-core-shell-host.md), Android host [07](../../../.scratch/shell-dogfood/issues/07-android-rust-device-core.md) (`RustHostBridge` + NDK `libtunebag_core.so`). Full-Domain **Chaquopy** embed is **parked and removed** ([06 wontfix](../../../.scratch/shell-dogfood/issues/06-android-embed-start-core.md)).

| Flavor | `origin_fetch` | `applicationId` |
|--------|----------------|-----------------|
| **full** | on (sideload / open store) | `dev.tunebag.shell` |
| **restricted** | off (Play / App Store safe) | `dev.tunebag.shell.store` |

## Layout

| Piece | Path |
|-------|------|
| Flutter app + flavors | `app/` (`productFlavors.full`, `restricted`) |
| Device core plugin (Kotlin seam) | `../macos/TunebagDeviceCore/android/` |
| Dart MediaSession | `../lib/playback/audio_service_media_session_port.dart` |
| Bag directory | `../lib/device_bag_layout.dart` → app documents `.tunebag/<name>/` |
| Launcher icon | `app/src/main/res/mipmap-*/ic_launcher.png` + API 26 `mipmap-anydpi-v26` adaptive (`@color/ic_launcher_background` + `@drawable/ic_launcher_foreground`) |

Brand icons come from `src/tunebag/static/favicon.svg` via `./scripts/generate_app_icons.sh` (shared with macOS).

## Build (release APK)

```bash
# From repo root — full SKU (default).
./scripts/package_apk_android.sh

# Store / restricted SKU (origin_fetch off)
FLAVOR=restricted ./scripts/package_apk_android.sh
```

Requires Flutter SDK (3.50+ template stack: AGP 9.3 / Gradle 9.5 / Kotlin 2.4), Android SDK + NDK, rustup target `aarch64-linux-android`, and JDK 17 for Flutter (`flutter config --jdk-dir=…` if Android Studio bundles JDK 25).

`package_apk_android.sh` runs `scripts/build_tunebag_core_android.sh` (release) and stages `libtunebag_core.so` into the plugin `jniLibs/arm64-v8a/` before `flutter build apk`. Full flavor also pulls **youtubedl-android** natives (`libpython.so` / `libpython.zip.so`) and stages the yt-dlp script into `app/src/full/assets/` via `bundle_ytdlp_android.sh`. Restricted omits both.

Debug signing is used for release buildType (sideload / dogfood). ABI: `arm64-v8a` only.

## Media / permissions

`AndroidManifest.xml` declares:

- `FOREGROUND_SERVICE` + `FOREGROUND_SERVICE_MEDIA_PLAYBACK`
- `audio_service` `AudioService` with `foregroundServiceType="mediaPlayback"`
- Notification channel id `dev.tunebag.playback` (Dart `AudioServiceConfig`)
- `FOREGROUND_SERVICE_CONNECTED_DEVICE` + `TunebagOnlineService` (`connectedDevice`) for Peer online on **unmetered Wi‑Fi** after open (inbound nudge + fill, shell-dogfood ticket 13); channel `dev.tunebag.online`; notif action **Exit** (not Stop)
- `POST_NOTIFICATIONS` (requested when online FGS starts on API 33+)
- Boot/headless start deferred — open Shell once after reboot so Device core + Peer listener bind

Bluetooth headset: skip → Tunebag **Skip**; previous → **cushion** (`ShellPlaybackController.mediaSkipPrevious`).

Album art for car Bluetooth (AVRCP): phone notification can show full-size art (same process), but the car reads a **binder copy** of `METADATA_KEY_ALBUM_ART` (~1MB limit; audio_service also attaches the bitmap twice). Tunebag hard-caps MediaSession art to **256px** (`prepareMediaSessionArt`), sets `ALBUM` / track number, and uses `mixId#track` as media id for albums.

### Cover art on car Bluetooth (smoke)

1. Play a mix that has a cover (phone notification must show art).
2. `adb shell dumpsys media_session` → session metadata includes `ALBUM_ART` (bitmap present) and `ALBUM`.
3. On the car display (e.g. Kia EV6): art appears; advance across mixes / album tracks and confirm refresh.
4. If still blank while Spotify/other apps work on the **same** phone: Developer options → Bluetooth AVRCP version → **1.6**, then forget/re-pair the car.

## Smoke (device) — after Rust Device core (dogfood 07)

1. Install `dist/tunebag-shell-android-full.apk` on an arm64 device.
2. Cold start succeeds (no `START_FAILED`); bag identity / device id present.
3. Playlog and Cache surfaces paint from Device core snapshots.
4. Cache tab: `capabilities.origin_fetch == true`.
5. After a mutation (e.g. Rate), section notices refresh the affected surface (not stuck until kill).

### Origin download (rust-origin-fetch)

- **hearthis / Bandcamp:** native HTTP inside `tunebag-core` (no extra binary).
- **YouTube / SoundCloud:** residual `yt-dlp` via bionic Python (`libpython.so`) + official yt-dlp **zipapp** staged by `bundle_ytdlp_android.sh` (pinned GitHub release; not the stale script inside the AAR). On start, `YtdlpAndroidEngine` unzips `libpython.zip.so`, copies the script, and sets `TUNEBAG_YTDLP_PYTHON` / `TUNEBAG_YTDLP` (+ LD/SSL/PYTHONHOME). When `libqjs.so` is present it also sets `TUNEBAG_YTDLP_JS_RUNTIME=quickjs:…` for EJS/nsig. Rust spawns `python script …`. Restricted must **not** ship the engine and keeps `origin_fetch` off.
- Android 10+ cannot exec from `filesDir`; do not ship glibc `yt-dlp_linux_aarch64`. YouTube also needs mesh `origin_cookies_set` from a desktop with working `TUNEBAG_COOKIES*`. Optional: set `TUNEBAG_YTDLP_USER_AGENT` (paste from `about:support`) so the Event carries an explicit UA for peers — not required for current yt-dlp; leave unset so yt-dlp picks clients from cookies alone.

### Follow-on

- Playlog plays a cached mix; lock-screen / notification / Bluetooth controls; screen off → audio continues.
- Pair via Peers (LAN); no UI listener on `:8787`.
- **Peer online (ticket 13):** Open on unmetered Wi‑Fi → “Tunebag on Wi‑Fi” notif; Home without playing → laptop nudge can sync/fill; **Exit** tears FGS down until reopen; leave Wi‑Fi/metered tears FGS down.

## Restricted flavor smoke

1. Install `dist/tunebag-shell-android-restricted.apk`.
2. Cache tab: `capabilities.origin_fetch == false`; banner shows waiting-for-peer / origin-unavailable (not lone origin).
3. After pairing a **full** Peer on LAN, peer fill and Catalog sync still work (same Dart + Device core paths).
4. Confirm no origin attempt / no yt-dlp binary in the restricted APK.
