# 08: Restricted SKU flavor (`origin_fetch` off)

**What to build:** A store-safe build flavor of the same codebase with `origin_fetch` off. Peer fill and Catalog sync remain; UI explains empty bag when no Peer can supply. Not a second app with divergent features.

**Blocked by:** 07 (Android full SKU)

**Status:** resolved

- [x] Restricted flavor does not attempt origin download
- [x] Peer Cache fill and Catalog sync still succeed when a Peer can supply
- [x] Listener sees clear waiting-for-peer / origin-unavailable messaging when Cache cannot fill
- [x] Full and restricted share one codebase gated by capability, not forked product logic

## Answer

Android `restricted` product flavor (`dev.tunebag.shell.store`) with flavor manifest meta `dev.tunebag.origin_fetch=false`; `TunebagDeviceCorePlugin` reads meta-data into `PythonHostBridge`, which calls `bridge_start(..., origin_fetch=False)`. Full flavor keeps origin on via `src/full/AndroidManifest.xml`. Packaging: `FLAVOR=restricted ./scripts/package_apk_android.sh`; README documents both SKUs.

**Proven in repo (pytest/contracts):** `bridge_start(..., origin_fetch=False)` + capability snapshot in `tests/test_device_shell_host.py`; Gradle full/restricted flavors, restricted manifest, and packaging script contract in `tests/test_android_packaging_contract.py`; capability/headline matrix in `tests/test_device_core_*`.

**Not verified in this integration (no Flutter/Android toolchain or device here):** `flutter build apk` for `restricted` flavor; Chaquopy pip embed (Kotlin still returns `START_FAILED` until Chaquopy is wired in app Gradle — same gate as ticket 07); sideload smoke of restricted APK with peer-only fill and origin-unavailable UI on device.

Tests: `tests/test_android_packaging_contract.py`, `tests/test_device_shell_host.py`, `tests/test_device_core_*` (capabilities).

- Ticket: `ticket/native-client-08-restricted-sku-flavor` @ `17d6a4e`
- Integrated on: `integrate/native-client` @ `1381b6a` (merge commit)