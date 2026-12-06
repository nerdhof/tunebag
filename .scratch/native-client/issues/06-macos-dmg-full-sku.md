# 06: macOS DMG full SKU

**What to build:** A drag-install macOS app (DMG/`.app`) that is the first shippable vertical slice: Player + Playlog + Peers + Cache, full `origin_fetch`, existing bag continuity—without requiring a separate Python/browser workflow for everyday use.

**Blocked by:** 04 (macOS play loop), 05 (macOS Peers + Cache)

**Status:** resolved

- [ ] Fresh machine can install from DMG and run the Shell without manual `pip`/`serve`
- [x] Full origin capability is on; lone Device can fill Cache from origin when needed
- [x] Opening the app reuses `~/.tunebag/<name>/` state when present
- [ ] Vertical slice behaviors from 04 and 05 work in the packaged build

## Answer

Embedded Python host seam (`PythonEmbed`, `PythonHostBridge`, `TunebagPythonEnvironment`), local `tunebag_device_core` plugin, and macOS packaging scripts (`scripts/bundle_python_macos.sh`, `scripts/package_dmg_macos.sh`). Packaged host defaults `origin_fetch=True`; bag continuity and JSON bridge seam covered by existing shell-host tests plus packaging contract tests.

**Not verified in this integration (Flutter toolchain absent here):** drag-install DMG on a clean Mac; full play loop / peers-cache E2E inside a built `.app`. Human follow-up: `flutter create` / `flutter pub get` under `apps/shell` if needed, run `scripts/bundle_python_macos.sh` then `scripts/package_dmg_macos.sh`, smoke the DMG on a machine without dev Python.

Tests: `tests/test_macos_packaging_contract.py`, `tests/test_device_shell_host.py` (`capabilities`, bag restart, `bridge_invoke_json`).

- Ticket: `ticket/native-client-06-macos-dmg-full-sku` @ `baffa00`
- Integrated on: `integrate/native-client` @ `da00863` (merge commit)