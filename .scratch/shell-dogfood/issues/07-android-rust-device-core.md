# 07: Android Shell on tunebag-core (Rust)

**What to build:** Sideloadable **full** Android Shell that hosts the **same** `tunebag-core` green slice as ticket 08 (JNI / `System.loadLibrary` over existing C ABI) — not Chaquopy. Unblocks multi-device pack smoke (ticket 02) after macOS stickiness on Rust (ticket 01).

**Blocked by:** 08

**Status:** needs-triage

- [ ] Android plugin hosts `tunebag-core` (`cdylib` + JNI) for `start` / `ping` / `invoke` / section notices (rename fail-closed host away from `PythonHostBridge`)
- [ ] NDK arm64 build wired into `package_apk_android.sh` (or successor)
- [ ] Start ABI passes manifest `dev.tunebag.origin_fetch` into session (restricted stays false)
- [ ] Full SKU smoke: fresh install → pair → Sync → peer fill → Playlog play against a laptop Peer (Python or Rust)
- [ ] Chaquopy full-Domain path stays `wontfix` (ticket 06)

## Acceptance

A phone full SKU Shell talks only to Device core API backed by Rust enough to join a laptop Peer bag: identity, Catalog sync, Cache fill from Peer, Playlog playback + notices + annotate verbs from the green slice. Restricted APK smoke is a short follow-up after full. Empty-bag / waiting-for-Peer chrome stays understandable.

## Working notes

- Decision: [ADR-0014](../../../docs/adr/0014-rust-device-core-shell-host.md).
- Predecessor: ticket 06 (Chaquopy) — parked after pydantic-core / native wheel wall.
- Reuse Flutter Shell + `TunebagDeviceCore` channel; mirror macOS `RustHostBridge` / C ABI — no second Rust API.
- Green slice semantics and port order live on ticket 08; this ticket is the Android host + APK smoke of that slice.
- Ticket 02 blocks on **01 + 07**.
