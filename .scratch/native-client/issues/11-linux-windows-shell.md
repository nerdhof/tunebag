# 11: Linux + Windows Shell installers

**What to build:** The same Flutter Shell as a full-SKU install on Linux and Windows (installer formats appropriate to each OS), reusing Device core API, playback split, and bag layout.

**Blocked by:** 06 (macOS DMG full SKU) — integrate tip unblocks packaging pattern.

**Status:** in progress (ticket branch)

- [ ] Linux install runs the Shell vertical slice (play, playlog, peers, cache) with full origin — **scripts + plugin landed; needs `flutter create --platforms=linux`, override merge, fresh-VM smoke**
- [ ] Windows install runs the same slice with full origin — **scripts + plugin landed; needs Windows Flutter build + EMBED_ZIP smoke**
- [x] OS media integration works at least for play/pause/next/previous on each desktop — **`audio_service` on Linux/Windows via `AudioServiceMediaSessionPort` (macOS still shim)**
- [x] Data stays under `~/.tunebag/<name>/` (or documented equivalent on Windows) without breaking Device identity — **`resolveTunebagRoot` + `windows/README.md` `%USERPROFILE%\.tunebag\`**