# Linux Shell platform tree

## Generate platform files (first time)

```bash
cd apps/shell
flutter create --platforms=linux --project-name tunebag_shell .
flutter pub get
```

Merge lifecycle + Python env overrides from `linux/overrides/` into `linux/`:

| Override | Purpose |
|----------|---------|
| `tunebag_python_environment.cc` | Sets `PYTHONHOME` / `PYTHONPATH` before plugin init |
| `my_application.cc` snippets | Window-close policy; `dev.tunebag/shell_lifecycle` channel |

`TunebagDeviceCore` registers on `dev.tunebag/device_core` (CPython embed via `common/python_embed.cc`).

## Embedded Python layout (ticket 11)

```text
<bundle>/data/tunebag/python/
  bin/python3.12
  lib/python3.12/site-packages/tunebag/...
```

Launch environment (inside bundle):

```bash
export PYTHONHOME="$PWD/data/tunebag/python"
export PYTHONPATH="$PYTHONHOME/lib/python3.12/site-packages:$PYTHONHOME/lib/python3.12"
```

## Full SKU tarball

```bash
# from repo root (Linux host + Flutter SDK)
./scripts/package_linux.sh
```

Extract `dist/Tunebag-*.tar.gz`, run `tunebag_shell` with the env vars above.

## Data directory

Bags live under `~/.tunebag/<device_name>/` (same as macOS; ADR-0013).

## Media keys

Release builds use `audio_service` (MPRIS) via `AudioServiceMediaSessionPort` — play, pause, next, and previous map to `ShellPlaybackController`.