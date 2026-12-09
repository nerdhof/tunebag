# 02: Section-notice subscribe on Rust host

**What to build:** Rust Device core exposes section-id notice subscribe/unsubscribe on the host ABI, and the macOS Rust backend wires it to the existing EventChannel so ShellViewHub can attach without failing closed.

**Blocked by:** 01

**Status:** ready-for-agent

- [ ] FFI (or equivalent host) subscribe/unsubscribe for section notices (ids only, same JSON shape as Python embed)
- [ ] macOS Rust host delivers notices onto `dev.tunebag/device_core/notices` without `NOTICES_FAILED`
- [ ] Unsubscribe is idempotent and safe across stop/restart
- [ ] Tests assert subscribe → emit (test or real emitter) → section id received at the bridge seam
