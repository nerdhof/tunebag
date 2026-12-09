# 02: Section-notice subscribe on Rust host

**What to build:** Rust Device core exposes section-id notice subscribe/unsubscribe on the host ABI, and the macOS Rust backend wires it to the existing EventChannel so ShellViewHub can attach without failing closed.

**Blocked by:** 01

**Status:** resolved

- [x] FFI (or equivalent host) subscribe/unsubscribe for section notices (ids only, same JSON shape as Python embed)
- [x] macOS Rust host delivers notices onto `dev.tunebag/device_core/notices` without `NOTICES_FAILED`
- [x] Unsubscribe is idempotent and safe across stop/restart
- [x] Tests assert subscribe → emit (test or real emitter) → section id received at the bridge seam

## Answer

Rust core now exposes section-id notice subscribe/unsubscribe on the C ABI (`tunebag_core_bridge_subscribe_notices` / `tunebag_core_bridge_unsubscribe_notices`), with the same ids-only JSON as the Python embed. Sections marked during an invoke are flushed after the session lock is released, so the host callback can re-enter `invoke`. The macOS `RustHostBridge.swift` wires this to `dev.tunebag/device_core/notices` instead of throwing, so ShellViewHub attaches without `NOTICES_FAILED` on the success path.

Tip: `2ceff3d` (feat(shell): wire Rust host section notices on macOS)
Merge: `d422393` (merge: rust-core-green-slice ticket 02 section notices)
