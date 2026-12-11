# 12: tunebag-core (Rust) behind same Device core API

**What to build:** Replace the Python-under-host backend with `tunebag-core` (Rust) implementing the same Device core API so Flutter call sites do not change. Companion/`serve` may still use Python until explicitly migrated or retired.

**Blocked by:** 07 (Android full SKU)

**Status:** resolved (AFK slice; full Device port remains)

## Acceptance (honest)

- [ ] Shell on at least one desktop and Android talks only to the Device core API backed by Rust — **partial:** macOS can select `TUNEBAG_CORE_BACKEND=rust` + linked `libtunebag_core`; Android still Python-only; Rust invoke subset only (read-only + lifecycle on existing bag).
- [ ] Catalog, pairing, Cache fill, and play signal paths keep product semantics — **partial:** golden parity for read-only cache/peers/capabilities snapshots on Python-seeded bag; playback/pairing/fill/write paths still Python-only.
- [x] Flutter Shell requires no call-site rewrite for the backend swap — MethodChannel unchanged; native plugin picks backend via env.
- [ ] Python host is no longer required for the packaged Shell path — **not yet:** bootstrap + full invoke table still need Python (`DeviceAgent`) or further Rust port; CPython embed remains default for release.

## Answer

AFK slice: `crates/tunebag-core` `cdylib` + `tunebag_core_*` C ABI (`include/tunebag_core.h`), `scripts/build_tunebag_core.sh`, session lifecycle and read-only `bridge_invoke` parity (`capabilities`, `isMetered`, `intents`, `peersSnapshot`, `cacheSnapshot`, `cacheSupplyHeadline`, `playerState`) on an existing `~/.tunebag/<name>/tunebag.sqlite` bag. macOS plugin: `DeviceCoreHostBridge`, `RustHostBridge`, `TUNEBAG_CORE_BACKEND` / `TUNEBAG_CORE_LIB` podspec hook. Remaining port map: `crates/tunebag-core/README.md`.

**Proven in repo (pytest/golden):** `tests/test_tunebag_core_golden.py`, `crates/tunebag-core/tests/golden_parity.rs`, macOS packaging contract updates in `tests/test_macos_packaging_contract.py`.

**Not verified in this integration (no full Shell/device AFK here):** `TUNEBAG_CORE_BACKEND=rust` macOS Shell smoke on fresh bag (bootstrap still Python); Android Rust backend; playback/pairing/cache-fill/origin via Rust.

Tests: `tests/test_tunebag_core_golden.py`, `crates/tunebag-core/tests/golden_parity.rs`, `tests/test_macos_packaging_contract.py`.

- Ticket: `ticket/native-client-12-tunebag-core-rust` @ `efa888c`
- Integrated on: `integrate/native-client` @ `5ae9007` (merge commit)

**Follow-on (2026-12-08):** Product Shell host path is the dogfood **green slice** — [ADR-0014](../../../docs/adr/0014-rust-device-core-shell-host.md), `.scratch/shell-dogfood/issues/08-rust-core-green-slice.md` (then Android 07). This AFK read-only slice is **not** product-ready.