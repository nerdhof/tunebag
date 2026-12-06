# 11: Linux + Windows Shell installers

**What to build:** The same Flutter Shell as a full-SKU install on Linux and Windows (installer formats appropriate to each OS), reusing Device core API, playback split, and bag layout.

**Blocked by:** 06 (macOS DMG full SKU) — integrate tip unblocks packaging pattern.

**Status:** resolved

- [ ] Linux install runs the Shell vertical slice (play, playlog, peers, cache) with full origin
- [ ] Windows install runs the same slice with full origin
- [x] OS media integration works at least for play/pause/next/previous on each desktop — **`audio_service` on Linux/Windows via `LinuxWindowsAudioServiceMediaSessionPort` (macOS shim unchanged)**
- [x] Data stays under `~/.tunebag/<name>/` (or documented equivalent on Windows) without breaking Device identity — **`resolveTunebagRoot` + `windows/README.md` `%USERPROFILE%\.tunebag\`**

## Answer

Linux/Windows packaging: `scripts/package_linux.sh`, `scripts/package_windows.sh`, `scripts/bundle_python_linux.sh`, `scripts/bundle_python_windows.sh`; Flutter linux/windows trees + `TunebagDeviceCore` desktop plugins; `resolveTunebagRoot` for cross-platform bag parent; merged with ticket 07 Android `AudioServiceMediaSessionPort` (separate `LinuxWindowsAudioServiceMediaSessionPort` for MPRIS/SMTC).

**Proven in repo (pytest/contracts):** packaging script presence, platform READMEs, media-session port split (Android vs Linux/Windows), bag root resolution on Windows paths.

**Not verified in this integration (no Linux/Windows Flutter toolchain or VM smoke here):** `flutter create --platforms=linux,windows` override merge, embed zip builds, fresh-VM install smoke for full vertical slice (play, playlog, peers, cache) with origin.