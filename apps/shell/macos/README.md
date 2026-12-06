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

The Device core plugin is a **path dependency** — no manual copy:

```yaml
dependencies:
  tunebag_device_core:
    path: macos/TunebagDeviceCore
```

`flutter pub get` registers `TunebagDeviceCorePlugin` (CPython embed via `PythonEmbed.mm`).

## Dev Python (no DMG yet)

```bash
pip install -e ".[dev]"   # repo root
export TUNEBAG_SRC="/path/to/tunebag/src"
export TUNEBAG_PYTHON_FRAMEWORK="$(brew --prefix python@3.12)/Frameworks/Python.framework"
cd apps/shell && flutter run -d macos
```

Optional: `TUNEBAG_PYTHON_LIB` for explicit `libpython` when not using the framework link in the podspec.

Smoke: no listener on `:8787`; data under `~/.tunebag/<name>/`; window close keeps host alive; Quit stops core.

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

Pytest covers `device_shell_host` and packaging contract (scripts, plugin tree, `origin_fetch`). DMG creation is manual until a macOS GitLab runner with Flutter is available.