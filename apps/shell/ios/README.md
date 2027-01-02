# Tunebag Shell — iOS (ticket 14, restricted SKU first)

Store-oriented **restricted** SKU ships first: `dev.tunebag.origin_fetch` off at native boot (Peer fill + Catalog still work when a full Peer is reachable). Full sideload SKU mirrors Android `full` flavor.

| SKU | `origin_fetch` | Bundle ID |
|-----|----------------|-----------|
| **restricted** (dogfood / App Store target) | off | `dev.tunebag.shell.store` |
| **full** (sideload / dev) | on | `dev.tunebag.shell` |

## Generate platform tree (first time)

Flutter is not vendored in CI; generate via prepare:

```bash
SCHEME=Restricted ./scripts/ci_prepare_shell_ios.sh
```

Or manually:

```bash
cd apps/shell
flutter create --platforms=ios --project-name tunebag_shell .
flutter pub get
```

`ci_prepare_shell_ios.sh` merges `ios/overrides/Runner/Info.plist` keys (audio background, Bonjour, camera, `origin_fetch`, `require_rust_core`) and wires `ios/Config/Restricted.xcconfig` or `Full.xcconfig` into `Flutter/Release.xcconfig` + `Debug.xcconfig`.

Device core plugin is a path dependency (`tunebag_device_core` → `macos/TunebagDeviceCore`). `flutter pub get` registers `TunebagDeviceCorePlugin` on iOS with `RustHostBridge` + `TunebagCore.xcframework`.

## Layout

| Piece | Path |
|-------|------|
| Flutter app + Xcode Runner | `Runner/` (generated, gitignored) |
| SKU xcconfigs | `Config/` |
| Device core plugin (Swift + xcframework) | `../macos/TunebagDeviceCore/ios/` |
| Dart MediaSession | `../lib/playback/audio_service_media_session_port.dart` |
| Bag directory | `../lib/device_bag_layout.dart` → sandbox documents `.tunebag/<name>/` |

## Build (release IPA)

```bash
# From repo root — Restricted dogfood SKU (default for ticket 14)
RELEASE=1 ./scripts/package_ipa_ios.sh

# With version stamp (CI / v* tags)
VERSION=0.1.0 SCHEME=Restricted RELEASE=1 ./scripts/package_ipa_ios.sh

# Full SKU (origin_fetch on; still no yt-dlp on iOS)
SCHEME=Full ./scripts/package_ipa_ios.sh
```

Requires Flutter SDK, Xcode, CocoaPods, and **Apple development or ad-hoc signing** for a device-installable IPA.

### Xcode smoke (current path)

Free Apple ID / personal team is enough for a plugged-in device: open `apps/shell/ios/Runner.xcworkspace` after `SCHEME=Restricted ./scripts/ci_prepare_shell_ios.sh` + `RELEASE=1 ./scripts/bundle_tunebag_core_ios.sh`, then Run on your iPhone. Profiles expire ~7 days on a free team.

### CI signing secrets (parked)

The `v*` `ios` job in `.github/workflows/release.yml` is **`if: false`** until you enroll in the Apple Developer Program and set secrets. When re-enabled, `scripts/ci_import_apple_signing.sh` expects:

| Secret | Purpose |
|--------|---------|
| `APPLE_CERTIFICATE_BASE64` | Base64-encoded `.p12` (development or ad-hoc distribution) |
| `APPLE_CERTIFICATE_PASSWORD` | Password for the `.p12` |
| `APPLE_PROVISIONING_PROFILE_BASE64` | Base64-encoded `.mobileprovision` covering `dev.tunebag.shell.store` |
| `APPLE_TEAM_ID` | Apple Developer Team ID |

Optional: `APPLE_PROVISIONING_PROFILE_NAME`. Flip `if: false` → remove it, add `ios` back to `release.needs` and `files`.

Local IPA export (paid team) uses [`ExportOptions-development.plist`](ExportOptions-development.plist). Override with `EXPORT_OPTIONS=/path/to.plist`.
## Media / Control Center

- `production_media_session_port.dart` routes iOS to `AudioServiceMediaSessionPort` (same handler as Android).
- `Info.plist` includes `UIBackgroundModes` → `audio`.
- Remote commands: skip → Tunebag **Skip**; previous → **cushion** (`ShellPlaybackController`).

## Smoke (device)

1. Build **Restricted** IPA; install on a registered device (development/ad-hoc profile).
2. Launch; Device core **`start` succeeds** (no stub `START_FAILED`).
3. Cache tab: `capabilities.origin_fetch == false`; bundle id `dev.tunebag.shell.store`.
4. QR-pair with a full Peer (macOS Shell) → Sync → fill → play (foreground; audio may continue in background).

## Notes

| Topic | Status |
|-------|--------|
| `TunebagCore.xcframework` | Built by `scripts/bundle_tunebag_core_ios.sh` |
| No CPython embed on iOS | By design — Restricted Peer fill only |
| App Store / TestFlight store pipeline | Still later — this track is dogfood IPA on `v*` |
