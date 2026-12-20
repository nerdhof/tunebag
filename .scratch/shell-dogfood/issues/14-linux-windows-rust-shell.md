# 14: Linux + Windows Rust Shell (CI publish)

**What to build:** Packaged Flutter Shells on Linux and Windows that default to in-process **`tunebag-core`** (same C ABI as macOS/Android), with Python as `TUNEBAG_CORE_BACKEND=python` escape hatch, Avahi / Win32 DNS-SD for LAN discovery, and **x64 tar.gz / zip** on every `v*` GitHub Release.

**Blocked by:** ADR-0014 macOS flip; shell-dogfood 11 NSD seam on macOS/Android (wire format reference).

**Status:** ready-for-human
**Agent:** claimed 2026-12-20

## Acceptance

- [x] Linux/Windows plugins host Rust via shared `rust_host_bridge` + `device_core_backend`; CMake links `TUNEBAG_CORE_LIB`
- [x] `origin_fetch` passed on start; packaged builds stamp `require_rust_core` / `TUNEBAG_REQUIRE_RUST_CORE`
- [x] Platform NSD: Avahi (Linux) + Win32 DNS-SD (Windows); paste locator remains escape hatch
- [x] `package_linux.sh` / `package_windows.sh` build+bundle core (bundled sqlite) + Python escape hatch
- [x] `ci_prepare_shell_{linux,windows}.sh` + release.yml jobs upload artifacts
- [x] ADR-0014 + platform READMEs + packaging contract tests updated
- [ ] **Human:** extract Linux tarball on a Linux box → `./tunebag-run.sh` → start → Peers refresh finds a Python/`tunebag serve` or macOS Peer on LAN (or paste locator)
- [ ] **Human:** extract Windows zip → `tunebag-run.cmd` → same vertical slice smoke
- [ ] Tag `v*` release includes linux-tarball + windows-zip assets

## Out of scope

- Store signing / Flatpak / AppImage / MS Store
- Non-x64
- Checking generated Runner trees into git
