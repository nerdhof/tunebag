# Windows Shell platform tree

## Generate platform files (first time)

```bash
cd apps/shell
flutter create --platforms=windows --project-name tunebag_shell .
flutter pub get
```

Merge overrides from `windows/overrides/` into `windows/runner/`:

| Override | Purpose |
|----------|---------|
| `tunebag_python_environment.cpp` | Sets `PYTHONHOME` / `PYTHONPATH` before plugin init |
| `flutter_window.cpp` snippets | Close window vs quit; `dev.tunebag/shell_lifecycle` channel |

## Embedded Python layout (ticket 11)

```text
<install>\data\python\
  python.exe
  python312.dll
  Lib\site-packages\tunebag\...
```

Launch environment:

```text
PYTHONHOME=%INSTALL%\data\python
PYTHONPATH=%PYTHONHOME%\Lib\site-packages
```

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