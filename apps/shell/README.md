# Tunebag Flutter Shell

**Listeners start here** — this is the supported product UI (see also the root [`README.md`](../../README.md) Getting started).

Cross-platform Shell host (macOS first per ticket 03). The Device core runs in-process through `tunebag.device_shell_host`; Flutter does not use the companion UI listener. Packaged DMG/APK/IPA builds need `flutter create` for the platform, embed/bundle scripts under `scripts/`, and install smoke on the target machine before claiming a listener-ready artifact.

**Current focus:** Catalog Queue, Explore seed, and `artistDelete` (see root [`AGENTS.md`](../../AGENTS.md)). macOS daily-driver on Rust is sticky (shell-dogfood 01 + 08); Android full SKU + laptop peer smoke are done (07 + 10). Parallel: multi-device pack smoke (02), NSD human smoke (11), Linux/Windows Shell human smoke (14). Tracker [`.scratch/shell-dogfood/`](../../.scratch/shell-dogfood/spec.md). File blocking friction surgically; visual polish is not the main track.

## Layout

| Path | Role |
|------|------|
| `lib/main.dart` | Entry; starts core + wires lifecycle channel |
| `lib/shell_lifecycle.dart` | Window-close vs app-quit policy (unit tested) |
| `lib/device_core/` | Stable `DeviceCoreClient` + MethodChannel invoke + `dev.tunebag/device_core/notices` EventChannel (section ids only, `{"section": "mixes"}`) |
| `lib/view_hub/` | `ShellViewHub`: pulls Device section DTOs on notice, soft/hard apply, pending overlay, Cache patch (`flutter test test/shell_view_hub_test.dart`) |
| `lib/peers/` | Pairing, discovery, sync (core API only) |
| `lib/cache/` | Cache groups + supply headline banner |
| `lib/device_name.dart` | Default `~/.tunebag/<name>/` resolution |
| `macos/` | Platform generate + override instructions |

## Setup

```bash
cd apps/shell
flutter create --platforms=macos --project-name tunebag_shell .
flutter pub get
```

Apply `macos/overrides/` per `macos/README.md`.

### YouTube cookies (Shell)

The Shell has no CLI flags. For yt-dlp YouTube auth, set env before launch (mutually exclusive):

```bash
TUNEBAG_COOKIES_FROM_BROWSER=firefox flutter run -d macos
# or: TUNEBAG_COOKIES=/path/to/cookies.txt flutter run -d macos
# Rust YouTube/SoundCloud origin: yt-dlp on PATH, or TUNEBAG_YTDLP=$(./scripts/locate_ytdlp.sh)
```

Same vars work when opening a packaged app from a terminal (`open` does not forward env on macOS — launch the binary under `Tunebag.app/Contents/MacOS/` instead).

## Tests

```bash
# Dart lifecycle seam (no macOS runner required)
flutter test test/shell_lifecycle_test.dart
flutter test test/peers_cache_smoke_test.dart

# Rust core tests (repo root)
cargo test -p tunebag-core
```

## Linux + Windows installers (Rust host)

Packaged Linux/Windows Shells use **`libtunebag_core`** only (same as macOS/Android). `v*` GitHub Releases publish `Tunebag-*-linux-x64.tar.gz` and `Tunebag-*-windows-x64.zip`.

```bash
# Linux tarball (Flutter + GTK + Avahi + Rust on Linux)
./scripts/package_linux.sh

# Windows zip (run on Windows)
./scripts/package_windows.sh
```

CI prepare (also invoked by the package scripts): `./scripts/ci_prepare_shell_linux.sh` / `./scripts/ci_prepare_shell_windows.sh`.

See `linux/README.md` and `windows/README.md` for `TUNEBAG_CORE_LIB`, `tunebag-run` launchers, bag paths (`%USERPROFILE%\.tunebag\` on Windows), and override merge steps.

## iOS scaffold (ticket 14, restricted first)

```bash
cd apps/shell && flutter create --platforms=ios --project-name tunebag_shell .
# Merge ios/overrides + ios/Config — see ios/README.md
./scripts/package_ipa_ios.sh              # SCHEME=Restricted (store) or Full
```

Device core native `start` is a **stub** until `tunebag-core` ships an iOS xcframework (ticket 12). Media uses `AudioServiceMediaSessionPort` on iOS; bag paths use sandbox documents like Android.

## macOS DMG smoke (ticket 06)

1. Build DMG: `./scripts/package_dmg_macos.sh` (from repo root; needs Flutter + Xcode).
2. On a machine **without** repo checkout: install DMG → launch `Tunebag.app`.
3. Confirm `lsof -i :8787` is empty (no companion UI listener).
4. With existing `~/.tunebag/<name>/`, app bar shows the same device id prefix.
5. Playlog: play a cached release (``just_audio`` decode in release builds).
6. Discover tab: search an artist name → Add → Catalog shows the artist (full SKU / **origin_fetch**).
7. Peers + Cache tabs: pairing PIN/SAS and cache headline with **origin_fetch** enabled.
8. Close window → process stays alive; **Quit** → clean shutdown.

## Peers / Cache smoke (ticket 05)

1. Start two Shell hosts (two bags / machines) with Peer listeners.
2. On host: **Offer to pair** → share PIN / QR (no Dart→Peer HTTPS).
3. On guest: **Scan QR** (camera) or paste locator + PIN → **Confirm** when SAS matches on both sides.
4. **Sync catalog with peers** then open **Cache** — rows should move from `pending` toward `cached`.
5. Restricted SKU: run host with `origin_fetch=False`; Cache banner should show origin unavailable until a full Peer is paired.