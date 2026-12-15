# 06: Package / locate yt-dlp (macOS + Android full)

**What to build:** Full SKUs can find or ship yt-dlp; restricted never ships/calls it.

**Blocked by:** 04

**Status:** resolved

- [x] macOS: `scripts/locate_ytdlp.sh` + Shell README docs
- [x] Android full: **youtubedl-android** via `fullImplementation` (bionic `libpython.so` + yt-dlp script in native lib dir); `YtdlpAndroidEngine` + `TUNEBAG_YTDLP_PYTHON` / `TUNEBAG_YTDLP`; restricted skips
- [x] Do **not** ship glibc `yt-dlp_linux_aarch64` in assets (Android 10+ W^X + wrong libc)
- [x] Smoke notes in android/macos READMEs
