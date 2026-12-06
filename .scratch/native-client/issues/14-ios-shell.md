# 14: iOS Shell (likely restricted SKU first)

**What to build:** An iOS Flutter Shell on the same Device core API stack, with Control Center / lock screen / Bluetooth remote commands, likely shipping first as a restricted (`origin_fetch` off) SKU for App Store policy.

**Blocked by:** 12 (tunebag-core Rust), 08 (Restricted SKU flavor)

**Status:** in progress (scaffold + contracts landed on ticket branch; core host + store ship blocked)

- [ ] iOS install is a full Device (identity, Catalog, Cache, Peer meet) via core
- [ ] Remote commands / Now Playing drive Play/Pause/Skip/Previous with Tunebag semantics
- [x] First store-oriented build can run with `origin_fetch` off and Peer fill (native read + plist/xcconfig; core stub until xcframework)
- [x] No Shell HTTP/SSE; same Flutter↔core API as other platforms (`dev.tunebag/device_core`)

**Landed on ticket (partial):**

- iOS plugin stub + `origin_fetch` from Info.plist (mirrors Android 08)
- `production_media_session_port` → `AudioServiceMediaSessionPort` on iOS
- `device_bag_layout` sandbox documents path
- `tests/test_ios_packaging_contract.py`, `scripts/package_ipa_ios.sh`, `ios/README.md`

**Open blockers:**

- `tunebag-core` iOS xcframework (ticket 12)
- `flutter create --platforms=ios` + Xcode Runner not generated in CI (no Flutter in agent env)
- Full Device semantics (pairing, fill, playback writes) after core port