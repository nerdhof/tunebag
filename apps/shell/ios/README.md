# Tunebag Shell — iOS (ticket 14, restricted SKU first)

Store-oriented **restricted** SKU ships first: `dev.tunebag.origin_fetch` off at native boot (Peer fill + Catalog still work when a full Peer is reachable). Full sideload SKU mirrors Android `full` flavor.

| SKU | `origin_fetch` | Bundle ID |
|-----|----------------|-----------|
| **restricted** (App Store target) | off | `dev.tunebag.shell.store` |
| **full** (sideload / dev) | on | `dev.tunebag.shell` |

## Generate platform tree (first time)

Flutter is not vendored in CI; generate locally:

```bash
cd apps/shell
flutter create --platforms=ios --project-name tunebag_shell .
flutter pub get
```

Merge overrides after generate:

| Override | Purpose |
|----------|---------|
| `ios/overrides/Runner/Info.plist` | `UIBackgroundModes` audio; `NSCameraUsageDescription` (pairing QR); default `dev.tunebag.origin_fetch` for store |
| `ios/Config/Full.xcconfig` | Full SKU bundle id + origin on |
| `ios/Config/Restricted.xcconfig` | Store bundle id + origin off |

Wire xcconfigs into Xcode **Runner** build configurations (or duplicate schemes `Full` / `Restricted` — see `ios/Config/README.md`).

Device core plugin is a path dependency (`tunebag_device_core` → `macos/TunebagDeviceCore`). `flutter pub get` registers `TunebagDeviceCorePlugin` on iOS.

## Layout

| Piece | Path |
|-------|------|
| Flutter app + Xcode Runner | `Runner/` (generated) |
| SKU xcconfigs | `Config/` |
| Device core plugin (Swift stub) | `../macos/TunebagDeviceCore/ios/` |
| Dart MediaSession | `../lib/playback/audio_service_media_session_port.dart` |
| Bag directory | `../lib/device_bag_layout.dart` → sandbox documents `.tunebag/<name>/` |

## Build (release IPA)

```bash
# From repo root — store / restricted SKU (default for ticket 14)
./scripts/bundle_tunebag_core_ios.sh   # documents xcframework blocker until ticket 12
./scripts/package_ipa_ios.sh

# Full SKU (origin_fetch on)
SCHEME=Full ./scripts/package_ipa_ios.sh
```

Requires Flutter SDK, Xcode, CocoaPods. **Device core `start` fails** until `tunebag-core` ships as an iOS xcframework linked from `StubHostBridge.swift` — expected until ticket 12 extends beyond the AFK slice.

## Media / Control Center

- `production_media_session_port.dart` routes iOS to `AudioServiceMediaSessionPort` (same handler as Android).
- `Info.plist` must include `UIBackgroundModes` → `audio` (override template).
- Remote commands: skip → Tunebag **Skip**; previous → **cushion** (`ShellPlaybackController`).

## Smoke (device / simulator)

1. Build **Restricted** scheme; launch on device.
2. Expect `START_FAILED` from core until xcframework lands — UI scaffold may still load if core start is deferred in a later slice.
3. When core host is wired: Cache tab shows `capabilities.origin_fetch == false`; Peers pairing works on LAN.
4. Playlog + lock screen / Control Center controls after decode path verified on hardware.

## Blockers (honest)

| Blocker | Owner / ticket |
|---------|----------------|
| No `tunebag-core` iOS staticlib / xcframework | 12 |
| No CPython embed on iOS (by design) | 14 + 12 |
| App Store policy / Phase timing per spec | product |