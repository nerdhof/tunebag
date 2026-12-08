# 06: Android Chaquopy embed + start-core

**What to build:** ~~Wire Chaquopy so a sideloadable full Shell APK can start Device core in-process.~~ **Parked.** Full-Domain CPython-on-Android via Chaquopy is not the phone path.

**Blocked by:** —

**Status:** wontfix

- [x] Chaquopy Gradle / bridge / staging attempt (removed from tree 2026-12-08)
- [ ] ~~Human APK start-core smoke~~ — superseded

## Answer

**Pivot (2026-12-08):** Stop pursuing Chaquopy as the product Android Device core host. Pip hit a hard wall on **`pydantic-core`** (no Android wheel on PyPI/Chaquopy); earlier cliffs (cryptography, zeroconf, Gradle/ABI/wheel staging) showed the same pattern — packaging the whole Python Domain for arm64 is a portability project, not dogfood.

Phone Devices should host **`tunebag-core` (Rust)** behind the existing Device core API (ADR-0013 / native-client 12). macOS keeps Python (or optional Rust) Shell for daily-driver dogfood (ticket 01). Multi-device pack smoke (ticket 02) waits on an Android Rust-backed Shell, not this Chaquopy ticket.

Successor: [07-android-rust-device-core](07-android-rust-device-core.md).

## Comments

### Scaffold removed

Chaquopy plugin, `bundle_python_android.sh`, staging tree, `chaquopy_java` compile dep, and Chaquopy-oriented `pyproject.toml` pins were deleted. `apps/shell/android/` keeps SKU flavors + MediaSession; Kotlin MethodChannel seam fails closed until dogfood 07.
