# 14: iOS Shell (likely restricted SKU first)

**What to build:** An iOS Flutter Shell on the same Device core API stack, with Control Center / lock screen / Bluetooth remote commands, likely shipping first as a restricted (`origin_fetch` off) SKU for App Store policy.

**Blocked by:** 12 (tunebag-core Rust), 08 (Restricted SKU flavor)

**Status:** in progress (scaffold integrated; core host + App Store ship blocked)

## Acceptance (honest)

- [ ] iOS install is a full Device (identity, Catalog, Cache, Peer meet) via core
- [ ] Remote commands / Now Playing drive Play/Pause/Skip/Previous with Tunebag semantics
- [x] First store-oriented build can run with `origin_fetch` off and Peer fill (native read + plist/xcconfig; core stub until xcframework)
- [x] No Shell HTTP/SSE; same Flutter↔core API as other platforms (`dev.tunebag/device_core`)

## Answer

Scaffold slice: iOS `TunebagDeviceCore` plugin stub (`StubHostBridge`), `origin_fetch` from Info.plist / `Restricted.xcconfig` vs `Full.xcconfig` (mirrors Android 08), sandbox `device_bag_layout` documents path, `production_media_session_port` routes to `AudioServiceMediaSessionPort` on iOS, packaging scripts (`scripts/package_ipa_ios.sh`, `scripts/bundle_tunebag_core_ios.sh`), `apps/shell/ios/README.md`. Core host remains stub until `tunebag-core` iOS xcframework lands (ticket 12).

**Proven in repo (pytest/packaging contract):** `tests/test_ios_packaging_contract.py` (plist gating, podspec, xcconfig, MethodChannel wiring).

**Not verified in this integration (no iOS Shell/device AFK here):** installable IPA on device/simulator; full Device bootstrap; Control Center / lock screen / Bluetooth remote command semantics; Peer fill end-to-end on iOS.

Tests: `tests/test_ios_packaging_contract.py`.

- Ticket: `ticket/native-client-14-ios-shell` @ `39bacaa`
- Integrated on: `integrate/native-client` @ `8722c0b` (merge commit)