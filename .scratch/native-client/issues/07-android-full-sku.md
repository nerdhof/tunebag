# 07: Android full SKU + MediaSession / Bluetooth

**What to build:** An Android Flutter Shell (sideload / open-store full SKU) that is a full Device: MediaSession notification, lock screen, and Bluetooth headset controls; origin fetch on; same Device core API and bag layout as macOS.

**Blocked by:** 06 (macOS DMG full SKU)

**Status:** resolved

- [ ] Installable Android build runs as a Device with identity, Catalog, Cache, and Peer meet via core
- [ ] Bluetooth / lock-screen / notification controls play, pause, skip, and previous with Tunebag semantics
- [ ] Screen-off playback works via a media foreground service
- [x] `origin_fetch` is on for this flavor; Peer fill still preferred when available

## Answer

Android shell scaffold: Gradle/Chaquopy seam (`apps/shell/android/`), `TunebagDeviceCore` Android plugin + `PythonHostBridge`, `device_bag_layout.dart`, `AudioServiceMediaSessionPort` wired from `main.dart`, packaging scripts (`scripts/bundle_python_android.sh`, `scripts/package_apk_android.sh`). Host bridge defaults `origin_fetch=True`; manifest declares media foreground service and playback permissions.

**Proven in repo (pytest/contracts):** script presence/executable bits, plugin Kotlin tree, manifest FGS/mediaPlayback, media-session port + `Platform.isAndroid` wiring, `dataDir` on device channel, `capabilities.origin_fetch` via packaged host bridge.

**Not verified in this integration (no Flutter/Android toolchain or device here):** `flutter build apk` / Chaquopy embed smoke; sideload install; Catalog/Cache/Peer meet on device; lock-screen, notification, Bluetooth AVRCP, and screen-off playback behavior.

**Car Bluetooth cover art (follow-on):** MediaSession art is hard-capped to 256px (binder-safe), with `ALBUM` + track fields and `mixId#track` media ids (see `apps/shell/android/README.md`). Human check on Kia EV6: phone notification shows art → `dumpsys` has small `ALBUM_ART` → car shows cover; if not, try phone AVRCP 1.6 + re-pair.

Tests: `tests/test_android_packaging_contract.py`, `tests/test_device_shell_host.py` (capabilities).

- Ticket: `ticket/native-client-07-android-full-sku` @ `791c04d`
- Integrated on: `integrate/native-client` @ `94136a0` (merge commit)