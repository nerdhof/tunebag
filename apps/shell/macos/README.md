# macOS Shell platform tree

## Generate platform files (first time)

```bash
cd apps/shell
flutter create --platforms=macos --project-name tunebag_shell .
flutter pub get
```

Merge lifecycle + Python env overrides from `macos/overrides/Runner/` into `macos/Runner/`:

| Override | Purpose |
|----------|---------|
| `AppDelegate.swift` | Window-close policy; `onAppQuit` channel; calls `TunebagPythonEnvironment.apply()` |
| `MainFlutterWindow.swift` | Hide window instead of terminating |
| `TunebagPythonEnvironment.swift` | `PYTHONHOME` / `PYTHONPATH` for bundled or dev tree |
| `Info.plist` | merge `NSBonjourServices` `_tunebag._tcp` + `NSLocalNetworkUsageDescription` (LAN discovery) + `NSCameraUsageDescription` (pairing QR scan) |
| `Configs/AppInfo.xcconfig` | `PRODUCT_NAME = Tunebag` (window + .app name); bundle id |
| `Assets.xcassets/AppIcon.appiconset/` | Tunebag brand dock/app icons (from `src/tunebag/static/favicon.svg`; transparent corners required for Dock rounding) |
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

`flutter pub get` registers `TunebagDeviceCorePlugin` (CPython embed via `PythonEmbed.mm`).

## Dev Python (no DMG yet)

```bash
# repo root — editable install so embed can import tunebag + deps
python -m pip install -e ".[dev]"   # or: uv sync

# Point the *pod* at CPython headers/libs (must match linked libpython):
export TUNEBAG_PYTHON_PREFIX="$(python3 -c 'import sys; print(sys.base_prefix or sys.prefix)')"
# Or Homebrew framework (if you have python@3.12+ framework):
# export TUNEBAG_PYTHON_FRAMEWORK="$(brew --prefix python@3.12)/Frameworks/Python.framework"

# Optional — TunebagPythonEnvironment also walks up from the .app to find src + .venv:
export TUNEBAG_SRC="$(pwd)/src"

# After changing TUNEBAG_PYTHON_* or the podspec, refresh pods:
(cd apps/shell/macos && pod install)

cd apps/shell && flutter run -d macos

# Optional YouTube cookies for yt-dlp (same semantics as serve --cookies-from-browser):
TUNEBAG_COOKIES_FROM_BROWSER=firefox flutter run -d macos
# Or a Netscape cookies file:
# TUNEBAG_COOKIES=/path/to/cookies.txt flutter run -d macos

# Rust origin (YouTube/SoundCloud): yt-dlp CLI on PATH, or:
# TUNEBAG_YTDLP=$(./scripts/locate_ytdlp.sh) flutter run -d macos
# Stage a copy for packaging hooks: STAGE_MACOS_APP=1 ./scripts/locate_ytdlp.sh
```

Debug entitlements turn **app sandbox off** so the embed can read repo `src/`, `.venv` site-packages, and browser cookie DBs. Release keeps sandbox on and expects the bundled Python SKU (browser cookies need a non-sandboxed run or a cookies file the app can read). Rust origin uses an external `yt-dlp` binary (`TUNEBAG_YTDLP` / PATH / adjacent to the executable); hearthis/Bandcamp do not need it. For pairing QR scan under a sandboxed Release build, enable **Camera** in Xcode Signing & Capabilities (`com.apple.security.device.camera` on `Runner/Release.entitlements`; flutter-create output, not always in git).

Also merge `macos/overrides/Runner/*` into `macos/Runner/` (lifecycle + `TunebagPythonEnvironment`) if you just ran `flutter create`. Ensure `TunebagPythonEnvironment.swift` is in the Xcode Runner target (Sources).

The podspec resolves Python in order: `TUNEBAG_PYTHON_PREFIX` → `TUNEBAG_PYTHON_FRAMEWORK` / Homebrew frameworks → `python3-config`.

Smoke: host starts without `:8787` UI; data under `~/.tunebag/<name>/`; window close keeps host alive; Quit stops core.

## Full SKU bundle + DMG (ticket 06)

```bash
# Stage CPython 3.12 + tunebag deps
./scripts/bundle_python_macos.sh

# Release .app + merge python tree + UDZO DMG (requires Flutter + Xcode)
./scripts/package_dmg_macos.sh
```

Bundled layout inside `.app`:

```text
Contents/Frameworks/Python.framework
Contents/Resources/python/lib/python3.12/site-packages/tunebag/...
```

`TunebagPythonEnvironment` sets `PYTHONHOME` to `Contents/Resources/python` on launch.

### Gatekeeper / signing

Ticket 06 targets sideload DMG. Unsigned builds need quarantine clear (`xattr -cr`) or Developer ID sign + notarize for clean VMs.

### CI note

Pytest covers `device_shell_host` and packaging contract (scripts, plugin tree, `origin_fetch`) — no DMG in unit CI. Tag releases (`v*`) build the dogfood DMG (+ Android full APK) via [`.github/workflows/release.yml`](../../../.github/workflows/release.yml); prepare the Runner tree with `./scripts/ci_prepare_shell_macos.sh` (also used by that workflow).
## Device core backend (Rust default, ticket 09)

The packaged Shell hosts **`tunebag-core` (Rust)** by default (ADR-0014). Python stays bundled as the escape hatch:

```bash
TUNEBAG_CORE_BACKEND=python open -a Tunebag     # packaged app, embedded CPython core
TUNEBAG_CORE_BACKEND=python flutter run -d macos
```

Dev run on Rust (links the dylib; the podspec drops the weak stubs, so re-run `pod install` after changing it):

```bash
export TUNEBAG_CORE_LIB="$(RELEASE=1 ./scripts/build_tunebag_core.sh)"   # from repo root
(cd apps/shell/macos && pod install) && cd apps/shell && flutter run -d macos
```

Without `TUNEBAG_CORE_LIB` an unpackaged dev build has no Rust core and falls back to Python (logged as `DEV FALLBACK`). `package_dmg_macos.sh` always links and verifies the core and stamps `dev.tunebag.require_rust_core`, so a packaged app never falls back (an unlinked core fails `start`). The Python escape hatch honours `originFetch`. Policy and tests: `crates/tunebag-core/README.md` (macOS backend selection).
