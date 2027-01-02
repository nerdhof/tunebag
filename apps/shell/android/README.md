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
| Music folder (Peers) | Default `bag/music`, or Android **Shared app media** (`Android/media/<pkg>/music` via `dev.tunebag/device_paths`) — not arbitrary SAF document-tree paths (Rust Cache needs POSIX) |
| Launcher icon | `app/src/main/res/mipmap-*/ic_launcher.png` + API 26 `mipmap-anydpi-v26` adaptive (`@color/ic_launcher_background` + `@drawable/ic_launcher_foreground`) |

Brand icons come from `apps/shell/brand/favicon.svg` via `./scripts/generate_app_icons.sh` (shared with macOS).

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
Pairing QR uses **flutter_zxing** (no ML Kit). `app/build.gradle` sets `lint { checkReleaseBuilds = false }` so CameraX’s JDK-17 lintVital crash does not block release APKs.

## Media / permissions

`AndroidManifest.xml` declares:

- `FOREGROUND_SERVICE` + `FOREGROUND_SERVICE_MEDIA_PLAYBACK`
- `audio_service` `AudioService` with `foregroundServiceType="mediaPlayback"`
- Notification channel id `dev.tunebag.playback` (Dart `AudioServiceConfig`)
- `FOREGROUND_SERVICE_CONNECTED_DEVICE` + `TunebagOnlineService` (`connectedDevice`) for Peer online on **unmetered Wi‑Fi** after open (inbound nudge + fill, shell-dogfood ticket 13); channel `dev.tunebag.online`; notif action **Exit** (not Stop)
- `POST_NOTIFICATIONS` (requested when online FGS starts on API 33+)
- Boot/headless start deferred — open Shell once after reboot so Device core + Peer listener bind

Bluetooth headset: skip → Tunebag **Skip**; previous → **cushion** (`ShellPlaybackController.mediaSkipPrevious`).

Album art for car Bluetooth (AVRCP BIP): the phone’s Bluetooth stack reads the session **bitmap** (`ALBUM_ART`), rescales to **200×200 JPEG**, and serves it over BIP. Tunebag normalizes covers to an opaque **320×320** centre-crop PNG, always attaches art (placeholder if missing), sets `ALBUM` / track fields, and publishes a **one-item MediaSession queue** (`queueIndex: 0`) so TRACK_CHANGED uses a spec-valid UID. Details: `.scratch/android-bt-cover-art/research.md`.

### Cover art on car Bluetooth (smoke)

1. **Phone:** Developer options → Bluetooth AVRCP Version → **1.6**, toggle Bluetooth (or reboot), then reconnect/re-pair the car so SDP advertises Cover Art + BIP.
2. Confirm: `adb shell dumpsys bluetooth_manager` → `AVRCP version: 1.6` and an `AvrcpCoverArtService:` block (`psm` set).
3. Play a Tunebag mix with a cover. While playing:
   ```bash
   adb shell dumpsys bluetooth_manager | sed -n '/Profile: AvrcpTargetService/,/^Profile:/p'
   ```
   Want: Tunebag `image=<Image source=2>`, `Queue: size=1`, `clients = [<car MAC>]`.
   (`dumpsys media_session` does **not** list bitmap keys.)
4. Car display (e.g. Kia EV6): art appears; skip across mixes / album tracks and confirm refresh.
5. If still blank after a skip: BIP may have connected late — try one more track change; see research Step 5 (re-announce) only if that pattern holds.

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

## Cold-start host-lane trace

Off by default. Works on release builds; the property lasts until reboot.

```bash
adb shell setprop log.tag.TunebagStartup DEBUG
adb shell am force-stop dev.tunebag.shell   # then open the app
adb logcat -s TunebagStartup
```

`<job> at=+Nms wait=Nms run=Nms`: queued N ms after process start, waited behind earlier host-lane jobs, then ran. Lines without `wait=` are steps inside a job or point markers.

The core also writes one line per CatalogJournal boot under the same tag, with or without the property: `tunebag-core journal boot: snapshot tail_events=N`, or `… full_replay events=N miss=<why>` when the Catalog snapshot could not be used.

## Restricted flavor smoke

1. Install `dist/tunebag-shell-android-restricted.apk`.
2. Cache tab: `capabilities.origin_fetch == false`; banner shows waiting-for-peer / origin-unavailable (not lone origin).
3. After pairing a **full** Peer on LAN, peer fill and Catalog sync still work (same Dart + Device core paths).
4. Confirm no origin attempt / no yt-dlp binary in the restricted APK.
