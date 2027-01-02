# Linux Shell platform tree

## System packages

Flutter Linux desktop needs the usual GTK toolchain. Pairing QR (`camera_desktop`) also needs GStreamer:

```bash
sudo apt-get install -y \
  clang cmake ninja-build pkg-config \
  libgtk-3-dev liblzma-dev \
  libavahi-client-dev libavahi-common-dev \
  libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev \
  gstreamer1.0-plugins-good gstreamer1.0-plugins-bad \
  gstreamer1.0-plugins-ugly
```

(`pkg-config` must resolve `gstreamer-1.0`, `gstreamer-app-1.0`, and `gstreamer-video-1.0`.)

## Generate platform files (first time)

```bash
cd apps/shell
flutter create --platforms=linux --project-name tunebag_shell .
flutter pub get
```

Or from repo root: `./scripts/ci_prepare_shell_linux.sh` (flutter create + merge overrides).

| Override | Purpose |
|----------|---------|
| `my_application.cc` snippets | Window-close policy; `dev.tunebag/shell_lifecycle` channel |

`TunebagDeviceCore` registers on `dev.tunebag/device_core`. Packaged builds link **`libtunebag_core.so`** (Rust) via `TUNEBAG_CORE_LIB`; LAN discovery uses **Avahi** (`_tunebag._tcp`).

## Rust core (packaged default)

```bash
# from repo root
export TUNEBAG_CORE_LIB="$(RELEASE=1 BUNDLED_SQLITE=1 ./scripts/build_tunebag_core.sh | tail -1)"
```

Packaging (`package_linux.sh`) builds the core, exports `TUNEBAG_CORE_LIB` for the plugin CMake, copies the `.so` into the Flutter bundle, and stamps `data/tunebag/require_rust_core`.

## Full SKU tarball

```bash
./scripts/package_linux.sh
```

Extract `dist/Tunebag-*-linux-x64.tar.gz`, run `./tunebag-run.sh` (sets `TUNEBAG_REQUIRE_RUST_CORE=1` + `LD_LIBRARY_PATH`).
