# macOS Shell platform tree

## Generate platform files (first time)

```bash
cd apps/shell
flutter create --platforms=macos --project-name tunebag_shell .
flutter pub get
```

Merge lifecycle overrides from `macos/overrides/Runner/` into `macos/Runner/`:

| Override | Purpose |
|----------|---------|
| `AppDelegate.swift` | Window-close policy; `onAppQuit` channel |
| `MainFlutterWindow.swift` | Hide window instead of terminating |
| `Info.plist` | merge `NSBonjourServices` `_tunebag._tcp` + `NSLocalNetworkUsageDescription` (LAN discovery) + `NSCameraUsageDescription` (pairing QR scan) |
| `DebugProfile.entitlements` / `Release.entitlements` | `com.apple.security.device.camera` for pairing QR (`flutter_zxing` / `camera_desktop`); Release keeps app-sandbox + network client/server |
| `Configs/AppInfo.xcconfig` | `PRODUCT_NAME = Tunebag` (window + .app name); bundle id |
| `Assets.xcassets/AppIcon.appiconset/` | Tunebag brand dock/app icons (from `apps/shell/brand/favicon.svg`; transparent corners required for Dock rounding) |
| `Resources/AppIcon.icns` | Complete icns (actool truncates; Now Playing badge needs this) |

Regenerate brand icons (macOS + Android) after editing the SVG:

```bash
./scripts/generate_app_icons.sh   # needs librsvg (`rsvg-convert`)
```

The Device core plugin is a **path dependency** — no manual copy:

```yaml
dependencies:
  tunebag_device_core:
    path: macos/TunebagDeviceCore
```

`flutter pub get` registers `TunebagDeviceCorePlugin` (Rust `libtunebag_core` via `RustHostBridge`).

## Dev run (Rust)

```bash
# from repo root — link the core into the pod
export TUNEBAG_CORE_LIB="$(RELEASE=1 ./scripts/build_tunebag_core.sh | tail -1)"
(cd apps/shell/macos && pod install)
cd apps/shell && flutter run -d macos

# Optional YouTube cookies for yt-dlp:
TUNEBAG_COOKIES_FROM_BROWSER=firefox flutter run -d macos
# Or: TUNEBAG_YTDLP=$(./scripts/locate_ytdlp.sh) flutter run -d macos
```

Smoke: host starts without `:8787` UI; data under `~/.tunebag/<name>/`; window close keeps host alive; Quit stops core.

`TUNEBAG_CORE_BACKEND=python` is **removed** and fails at start.

## Full SKU DMG

```bash
./scripts/package_dmg_macos.sh
```

Bundles `Contents/Frameworks/libtunebag_core.dylib` and stamps `dev.tunebag.require_rust_core`.

### Gatekeeper / signing

Sideload DMG. Unsigned builds need quarantine clear (`xattr -cr`) or Developer ID sign + notarize.

### CI note

Tag releases (`v*`) build the dogfood DMG (+ Android full APK) via [`.github/workflows/release.yml`](../../../.github/workflows/release.yml); prepare the Runner tree with `./scripts/ci_prepare_shell_macos.sh`.
