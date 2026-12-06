# macOS Shell platform tree

The Flutter CLI was not available in CI when ticket 03 landed. Generate the platform project locally, then apply the overrides below.

## Generate platform files

```bash
cd apps/shell
flutter create --platforms=macos --project-name tunebag_shell .
flutter pub get
```

## Lifecycle overrides (ticket 03)

Replace or merge these files from `macos/overrides/` into `macos/Runner/`:

- `AppDelegate.swift` — `applicationShouldTerminateAfterLastWindowClosed` → `false`; `applicationWillTerminate` → Dart `onAppQuit`
- `MainFlutterWindow.swift` — intercept window close → hide instead of terminate

Register the local plugin in `pubspec.yaml`:

```yaml
dependencies:
  tunebag_device_core:
    path: macos/TunebagDeviceCore
```

Copy `macos/overrides/TunebagDeviceCore/` to `macos/TunebagDeviceCore/` and add it to the Xcode workspace per [Flutter macOS federated plugin](https://docs.flutter.dev/packages-and-plugins/developing-packages#federated-plugins).

## Dev Python / embed

The Device core runs **in-process** via embedded CPython (ticket 06 bundles a framework). Until then:

1. Install tunebag in a venv at the repo root: `pip install -e ".[dev]"`
2. Export before `flutter run`:
   - `TUNEBAG_PYTHON_LIB` — path to `libpython3.12.dylib` (Homebrew: `$(brew --prefix python@3.12)/Frameworks/Python.framework/Versions/3.12/Python`)
   - `PYTHONPATH` — repo `src` (and venv site-packages if needed)

Smoke: no listener on `:8787`; `~/.tunebag/<name>/tunebag.sqlite` updates; window close keeps process alive; Quit stops core.