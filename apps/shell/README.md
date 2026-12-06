# Tunebag Flutter Shell

Cross-platform Shell host (macOS first per ticket 03). The Device core runs in-process through `tunebag.device_shell_host`; Flutter does not use the companion UI listener.

## Layout

| Path | Role |
|------|------|
| `lib/main.dart` | Entry; starts core + wires lifecycle channel |
| `lib/shell_lifecycle.dart` | Window-close vs app-quit policy (unit tested) |
| `lib/device_core/` | Stable `DeviceCoreClient` + MethodChannel |
| `lib/device_name.dart` | Default `~/.tunebag/<name>/` resolution |
| `macos/` | Platform generate + override instructions |

## Setup

```bash
cd apps/shell
flutter create --platforms=macos --project-name tunebag_shell .
flutter pub get
```

Apply `macos/overrides/` per `macos/README.md`.

## Tests

```bash
# Dart lifecycle seam (no macOS runner required)
flutter test test/shell_lifecycle_test.dart

# Python host seam (repo root)
cd ../..
TUNEBAG_SHELL_SKIP_BACKGROUND=1 pytest tests/test_device_shell_host.py
```