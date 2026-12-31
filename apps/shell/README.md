# Tunebag Flutter Shell

**Listeners start here** — this is the supported product UI (see also the root [`README.md`](../../README.md) Getting started).

Cross-platform Shell host (macOS first per ticket 03). The Device core runs in-process through `tunebag.device_shell_host`; Flutter does not use the companion UI listener. Packaged DMG/APK/IPA builds need `flutter create` for the platform, embed/bundle scripts under `scripts/`, and install smoke on the target machine before claiming a listener-ready artifact.

**Current focus:** human smoke / dogfood on shipped Catalog Queue, Explore seed, and `artistDelete` (see root [`AGENTS.md`](../../AGENTS.md)). macOS daily-driver on Rust is sticky (shell-dogfood 01 + 08); Android full SKU + laptop peer smoke are done (07 + 10); peer-online FGS (13) is human-smokeable. Parallel: multi-device pack smoke (02), NSD human smoke (11), Linux/Windows Shell human smoke (14). Tracker [`.scratch/shell-dogfood/`](../../.scratch/shell-dogfood/spec.md). File blocking friction surgically; visual polish is not the main track.

## Layout

Surfaces (tab order under 840px bottom nav / ≥840px rail): **Playlog** → **Intents** → **Catalog** → **Discover** → **Cache** → **Peers** → **Activity**, plus the always-on **Player** bar. Verb contract: [`docs/UI-ACTIONS.md`](../../docs/UI-ACTIONS.md).

| Path | Role |
|------|------|
| `lib/main.dart` | Entry; starts core + wires lifecycle channel |
| `lib/shell_scaffold.dart` | Nav items, rail / bar breakpoint (840px), Player placement |
| `lib/shell_lifecycle.dart` | Window-close vs app-quit policy (unit tested) |
| `lib/device_core/` | Stable `DeviceCoreClient` + MethodChannel invoke + `dev.tunebag/device_core/notices` EventChannel (section ids only, `{"section": "mixes"}`) |
| `lib/view_hub/` | `ShellViewHub`: pulls Device section DTOs on notice, soft/hard apply, pending overlay, Cache patch (`flutter test test/shell_view_hub_test.dart`) |
| `lib/playlog/` | Playlog past / Current / upcoming |
| `lib/intents/` | Intent cards, device hours, sequence |
| `lib/catalog/` | Artists, releases, Queue |
| `lib/discover/` | Artist name search + Add (full SKU) |
| `lib/cache/` | Cache groups, Metered, Fill all (`cacheSupplyHeadline` is fetched; not painted as a banner yet) |
| `lib/peers/` | Pairing, discovery, sync, music folder, Origin cookies |
| `lib/peer_online/` | Peer-online: Android foreground-service gate, OS Metered push, live Peers / fill in the notification (`flutter test test/peer_online_test.dart`) |
| `lib/activity/` | Read-only agent Activity |
| `lib/player/` | Player bar + seekbar (local + remote takeover chrome) |
| `lib/device_name.dart` | Default `~/.tunebag/<name>/` resolution |
| `macos/` | Platform generate + override instructions |

## Setup

```bash
cd apps/shell
flutter create --platforms=macos --project-name tunebag_shell .
flutter pub get
```

Apply `macos/overrides/` per `macos/README.md`.

### Prerequisites (desktop)

- **ffmpeg** on `PATH` (or Homebrew `/opt/homebrew/bin` / `/usr/local/bin`) — Cache fill remuxes before commit ([ADR-0018](../../docs/adr/0018-seekable-file-at-cache-fill.md)). Override with `TUNEBAG_FFMPEG`.
- **yt-dlp** on `PATH`, or `TUNEBAG_YTDLP=$(./scripts/locate_ytdlp.sh)` — origin download from Rust.

### YouTube cookies (Shell)

Prefer the **Peers** tab: Origin cookies → From browser (desktop) / Cookie file / Clear. Launch-time env still works (mutually exclusive; useful for CI / scripted runs):

```bash
TUNEBAG_COOKIES_FROM_BROWSER=firefox flutter run -d macos
# or: TUNEBAG_COOKIES=/path/to/cookies.txt flutter run -d macos
```

Same vars work when opening a packaged app from a terminal (`open` does not forward env on macOS — launch the binary under `Tunebag.app/Contents/MacOS/` instead). Mesh-shared cookie pool: [ADR-0016](../../docs/adr/0016-origin-cookie-events.md).

### Android peer-online FGS

On Android, unmetered Wi‑Fi can keep a Peer-online foreground service (inbound nudge + fill). See [`android/README.md`](android/README.md) (shell-dogfood 13). No in-app toggle; notification **Exit** tears it down.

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

1. Build DMG: `./scripts/package_dmg_macos.sh` (from repo root; needs Flutter + Xcode + ffmpeg + yt-dlp).
2. On a machine **without** repo checkout: install DMG → launch `Tunebag.app`.
3. Confirm `lsof -i :8787` is empty (no companion UI listener).
4. With existing `~/.tunebag/<name>/`, app bar shows the same device id prefix.
5. Playlog: play a cached release (``just_audio`` decode in release builds).
6. Discover tab: search an artist name → Add → Catalog shows the artist (full SKU / **origin_fetch**).
7. Peers + Cache tabs: pairing PIN/SAS; Cache rows fill under **origin_fetch** (Metered / Fill all); Peers Origin cookies UI when needed.
8. Close window → process stays alive; **Quit** → clean shutdown.

## Peers / Cache smoke (ticket 05)

1. Start two Shell hosts (two bags / machines) with Peer listeners.
2. On host: **Offer to pair** → share PIN / QR (no Dart→Peer HTTPS).
3. On guest: **Scan QR** (camera) or paste locator + PIN → **Confirm** when SAS matches on both sides.
4. **Sync catalog with peers** then open **Cache** — rows should move from `pending` toward `cached`.
5. Restricted SKU: run host with `origin_fetch=False`; Cache fill should stay peer-dependent until a full Peer is paired (no origin rows advancing without a peer File).
