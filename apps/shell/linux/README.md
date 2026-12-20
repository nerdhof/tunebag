# Linux Shell platform tree

## Generate platform files (first time)

```bash
cd apps/shell
flutter create --platforms=linux --project-name tunebag_shell .
flutter pub get
```

Or from repo root: `./scripts/ci_prepare_shell_linux.sh` (flutter create + merge overrides).

Merge lifecycle + Python env overrides from `linux/overrides/` into `linux/`:

| Override | Purpose |
|----------|---------|
| `tunebag_python_environment.cc` | Sets `PYTHONHOME` / `PYTHONPATH` before plugin init (escape hatch) |
| `my_application.cc` snippets | Window-close policy; `dev.tunebag/shell_lifecycle` channel |

`TunebagDeviceCore` registers on `dev.tunebag/device_core`. Packaged builds link **`libtunebag_core.so`** (Rust) via `TUNEBAG_CORE_LIB`; LAN discovery uses **Avahi** (`_tunebag._tcp`). `TUNEBAG_CORE_BACKEND=python` selects the embedded CPython host.

## Rust core (packaged default)

```bash
# from repo root
RELEASE=1 BUNDLED_SQLITE=1 ./scripts/build_tunebag_core.sh
export TUNEBAG_CORE_LIB="$(RELEASE=1 BUNDLED_SQLITE=1 ./scripts/build_tunebag_core.sh | tail -1)"
```

Packaging (`package_linux.sh`) builds the core, exports `TUNEBAG_CORE_LIB` for the plugin CMake, copies the `.so` into the Flutter bundle, and stamps `data/tunebag/require_rust_core` so an unlinked core cannot silently fall back to Python.

## Embedded Python layout (escape hatch)

```text
<bundle>/data/tunebag/python/
  bin/python3.12
  lib/python3.12/site-packages/tunebag/...
```

`./tunebag-run.sh` sets `TUNEBAG_REQUIRE_RUST_CORE=1`, `LD_LIBRARY_PATH`, and `PYTHONHOME` / `PYTHONPATH` for the escape hatch.

## Full SKU tarball

```bash
# from repo root (Linux host + Flutter SDK)
./scripts/package_linux.sh
```

Extract `dist/Tunebag-*-linux-x64.tar.gz`, run `./tunebag-run.sh`.

## Data directory

Bags live under `~/.tunebag/<device_name>/` (same as macOS; ADR-0013).

## Media keys

Release builds use `audio_service` (MPRIS) via `AudioServiceMediaSessionPort` — play, pause, next, and previous map to `ShellPlaybackController`.
