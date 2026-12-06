# 12: tunebag-core (Rust) behind same Device core API

**What to build:** Replace the Python-under-host backend with `tunebag-core` (Rust) implementing the same Device core API so Flutter call sites do not change. Companion/`serve` may still use Python until explicitly migrated or retired.

**Blocked by:** 07 (Android full SKU)

**Status:** ready-for-human (AFK slice landed; full port remains)

## Acceptance (honest)

- [ ] Shell on at least one desktop and Android talks only to the Device core API backed by Rust — **partial:** macOS can select `TUNEBAG_CORE_BACKEND=rust` + linked `libtunebag_core`; Android still Python-only; Rust invoke subset only (read-only + lifecycle on existing bag).
- [ ] Catalog, pairing, Cache fill, and play signal paths keep product semantics — **partial:** golden parity for read-only cache/peers/capabilities snapshots on Python-seeded bag; playback/pairing/fill/write paths still Python-only.
- [x] Flutter Shell requires no call-site rewrite for the backend swap — MethodChannel unchanged; native plugin picks backend via env.
- [ ] Python host is no longer required for the packaged Shell path — **not yet:** bootstrap + full invoke table still need Python (`DeviceAgent`) or further Rust port; CPython embed remains default for release.

## Landed (ticket branch)

- `crates/tunebag-core` cdylib, `tunebag_core_*` C ABI, `scripts/build_tunebag_core.sh`
- Golden tests: `tests/test_tunebag_core_golden.py`, `crates/tunebag-core/tests/golden_parity.rs`
- macOS: `DeviceCoreHostBridge`, `RustHostBridge`, `TUNEBAG_CORE_BACKEND` / `TUNEBAG_CORE_LIB` podspec hook
- Remaining port: `crates/tunebag-core/README.md`