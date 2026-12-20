# Windows Shell platform tree

## Generate platform files (first time)

```bash
cd apps/shell
flutter create --platforms=windows --project-name tunebag_shell .
flutter pub get
```

Or from repo root: `./scripts/ci_prepare_shell_windows.sh` (flutter create + merge overrides).

Merge overrides from `windows/overrides/` into `windows/runner/`:

| Override | Purpose |
|----------|---------|
| `tunebag_python_environment.cpp` | Sets `PYTHONHOME` / `PYTHONPATH` before plugin init (escape hatch) |
| `flutter_window.cpp` snippets | Close window vs quit; `dev.tunebag/shell_lifecycle` channel |

`TunebagDeviceCore` registers on `dev.tunebag/device_core`. Packaged builds link **`tunebag_core.dll`** (Rust) via `TUNEBAG_CORE_LIB`; LAN discovery uses **Win32 DNS-SD**. `TUNEBAG_CORE_BACKEND=python` selects the embedded CPython host.

## Rust core (packaged default)

```bash
# from repo root on Windows (MSYS/MINGW or bash)
RELEASE=1 BUNDLED_SQLITE=1 ./scripts/build_tunebag_core.sh
export TUNEBAG_CORE_LIB="$(RELEASE=1 BUNDLED_SQLITE=1 ./scripts/build_tunebag_core.sh | tail -1)"
```

Packaging (`package_windows.sh`) builds with bundled sqlite, exports `TUNEBAG_CORE_LIB`, copies the DLL next to `tunebag_shell.exe`, and stamps `data/tunebag/require_rust_core`.

## Embedded Python layout (escape hatch)

```text
<install>\data\python\
  python.exe
  python312.dll
  Lib\site-packages\tunebag\...
```

`tunebag-run.cmd` sets `TUNEBAG_REQUIRE_RUST_CORE=1` and `PYTHONHOME` / `PYTHONPATH` for the escape hatch.

## Data directory (ADR-0013)

Device bags use **`%USERPROFILE%\.tunebag\<device_name>\`** (documented Windows equivalent of `~/.tunebag/<name>/`). Dart resolves this via `USERPROFILE` in `lib/device_name.dart`.

## Full SKU zip

```bash
# on Windows with Flutter SDK
./scripts/package_windows.sh
```

Or stage Python on a build host with `EMBED_ZIP=python-3.12.*-embed-amd64.zip`.

## Media keys

Release builds use `audio_service` (System Media Transport Controls) for play, pause, next, and previous.
