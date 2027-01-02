# 14: iOS Shell (likely restricted SKU first)

**What to build:** An iOS Flutter Shell on the same Device core API stack, with Control Center / lock screen / Bluetooth remote commands, likely shipping first as a restricted (`origin_fetch` off) SKU for App Store policy.

**Blocked by:** ~~12 (tunebag-core Rust)~~ — green slice done; iOS xcframework extension landed for dogfood IPA.

**Status:** ready-for-human

## Acceptance (honest)

- [ ] iOS install is a full Device (identity, Catalog, Cache, Peer meet) via core
- [ ] Remote commands / Now Playing drive Play/Pause/Skip/Previous with Tunebag semantics
- [x] First store-oriented build can run with `origin_fetch` off and Peer fill (native read + plist/xcconfig; `RustHostBridge` + `TunebagCore.xcframework`)
- [x] No Shell HTTP/SSE; same Flutter↔core API as other platforms (`dev.tunebag/device_core`)
- [x] `v*` iOS job wired but **parked** (`if: false`) — Xcode smoke until Apple Developer secrets
- [ ] Human device smoke (Xcode): start → QR pair → Sync/fill/play (foreground)

## Answer

Dogfood slice: `scripts/build_tunebag_core_ios.sh` + `bundle_tunebag_core_ios.sh` → `TunebagCore.xcframework`; iOS plugin `RustHostBridge` / `TunebagLanDiscovery` / full MethodChannel+notices parity with macOS; `ci_prepare_shell_ios.sh` + hardened `package_ipa_ios.sh`; `release.yml` `ios` job (fails loud without Apple secrets). App Store / TestFlight store pipeline remains later.

**Proven in repo (pytest/packaging contract):** `tests/test_ios_packaging_contract.py` (plist gating, podspec xcframework, Rust host, release workflow, Bonjour keys).

**Not verified in this integration (needs registered device + signing):** installable IPA on hardware; full Device bootstrap end-to-end; Control Center / lock screen / Bluetooth remote command semantics; Peer fill end-to-end on iOS.

Tests: `tests/test_ios_packaging_contract.py`.
