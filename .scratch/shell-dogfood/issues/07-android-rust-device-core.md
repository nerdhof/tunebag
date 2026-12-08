# 07: Android Shell on tunebag-core (Rust)

**What to build:** Sideloadable **full** Android Shell that starts Device core via **`tunebag-core`** (same Device core API / MethodChannel as today) — not Chaquopy/CPython Domain embed. Unblocks multi-device pack smoke (ticket 02) after macOS daily-driver stickiness (ticket 01).

**Blocked by:** 01

**Status:** needs-triage

- [ ] Android plugin hosts `tunebag-core` (`cdylib` / JNI or existing C ABI) for `start` / `ping` / `invoke` / section notices
- [ ] Enough Rust surface for dogfood pair → Sync → peer fill → Playlog play (write paths as needed; extend native-client 12 map)
- [ ] `./scripts/package_apk_android.sh` (or Rust-linked successor) produces sideloadable full APK; Q4-style start-core smoke on arm64
- [ ] Chaquopy full-Domain path stays `wontfix` (ticket 06) unless explicitly revived

## Acceptance

A phone full SKU Shell talks only to Device core API backed by Rust enough to join a laptop Peer bag: identity, Catalog sync, Cache fill from Peer, Playlog playback. Origin fetch on full SKU remains a capability; empty-bag / waiting-for-Peer chrome stays understandable.

## Working notes

- Predecessor: ticket 06 (Chaquopy) — parked after pydantic-core / native wheel wall.
- Reuse Flutter Shell + `TunebagDeviceCore` channel; swap host backend like macOS `TUNEBAG_CORE_BACKEND=rust`.
- Prefer extending `crates/tunebag-core` invoke table over reopening Python-on-Android packaging.
- Ticket 02 should block on **01 + 07** once this is triaged `ready-for-agent` / in progress.
