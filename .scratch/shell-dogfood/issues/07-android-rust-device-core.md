# 07: Android Shell on tunebag-core (Rust)

**What to build:** Sideloadable **full** Android Shell that hosts the **same** `tunebag-core` green slice as ticket 08 (JNI / `System.loadLibrary` over existing C ABI) — not Chaquopy. Unblocks multi-device pack smoke (ticket 02) after macOS stickiness on Rust (ticket 01).

**Blocked by:** —

**Status:** resolved

- [x] Android plugin hosts `tunebag-core` (`cdylib` + JNI) for `start` / `ping` / `invoke` / section notices (rename fail-closed host away from `PythonHostBridge`)
- [x] NDK arm64 build wired into `package_apk_android.sh` (or successor)
- [x] Start ABI passes manifest `dev.tunebag.origin_fetch` into session (restricted stays false)
- [x] Full SKU smoke: fresh install → pair → Sync → peer fill → Playlog play against a laptop Peer (Python or Rust) — see [10-android-laptop-peer-sync-smoke](10-android-laptop-peer-sync-smoke.md) (2026-12-13, SM_G970F ↔ Python laptop `:8788`)
- [x] Chaquopy full-Domain path stays `wontfix` (ticket 06)

## Acceptance

A phone full SKU Shell talks only to Device core API backed by Rust enough to join a laptop Peer bag: identity, Catalog sync, Cache fill from Peer, Playlog playback + notices + annotate verbs from the green slice. Restricted APK smoke is a short follow-up after full. Empty-bag / waiting-for-Peer chrome stays understandable.

## Working notes

- Decision: [ADR-0014](../../../docs/adr/0014-rust-device-core-shell-host.md).
- Predecessor: ticket 06 (Chaquopy) — parked after pydantic-core / native wheel wall.
- Reuse Flutter Shell + `TunebagDeviceCore` channel; mirror macOS `RustHostBridge` / C ABI — no second Rust API.
- Green slice semantics and port order live on ticket 08; this ticket is the Android host + APK smoke of that slice.
- Ticket 02 blocks on **01 + 07**.

## Decisions (2026-12-13)

1. **Peer discovery for first smoke:** known locator is fine (typed / pre-known Peer URL). Full mDNS browse/advertise on Android is not required for 07 acceptance.
2. **Smoke target:** real arm64 device (not emulator). Matches `arm64-v8a`-only packaging.
3. **Background networking / FGS when app is backgrounded:** follow-up if peer fill dies in background — not in 07. 07 acceptance is foreground install → pair → Sync → peer fill → Playlog play.

## Answer

Android Shell hosts the same `tunebag-core` green slice as macOS via NDK `libtunebag_core.so` + JNI:

- Kotlin `RustHostBridge` replaced fail-closed `PythonHostBridge`; plugin wires start/ping/invoke/notices; `origin_fetch` still from flavor meta-data `dev.tunebag.origin_fetch`.
- Crate: `android_jni` module (cfg Android) + bundled sqlite; `scripts/build_tunebag_core_android.sh` builds `aarch64-linux-android` and stages `jniLibs/arm64-v8a/`.
- `package_apk_android.sh` builds the NDK core (release) before `flutter build apk`.

**Proven in repo:** packaging + notice-channel contracts; host `cargo build`/`cargo test -p tunebag-core`; NDK debug `.so` build on this machine.

**Human smoke (2026-12-13):** SM_G970F full SKU — pair, Sync, peer cache fill, playback against Python `tunebag serve` laptop Peer. Friction log: [10-android-laptop-peer-sync-smoke](10-android-laptop-peer-sync-smoke.md).

**Parked (not focus):** restricted-SKU APK install smoke (`FLAVOR=restricted`, `origin_fetch` off + peer fill still works) — before Play/store ship only; human decision 2026-12-13.

**Still later:** background networking / FGS if peer fill dies when app is backgrounded (not 07 foreground acceptance).
