# 11: Linux + Windows Shell installers

**What to build:** The same Flutter Shell as a full-SKU install on Linux and Windows (installer formats appropriate to each OS), reusing Device core API, playback split, and bag layout.

**Blocked by:** 06 (macOS DMG full SKU)

**Status:** ready-for-agent

- [ ] Linux install runs the Shell vertical slice (play, playlog, peers, cache) with full origin
- [ ] Windows install runs the same slice with full origin
- [ ] OS media integration works at least for play/pause/next/previous on each desktop
- [ ] Data stays under `~/.tunebag/<name>/` (or documented equivalent on Windows) without breaking Device identity
