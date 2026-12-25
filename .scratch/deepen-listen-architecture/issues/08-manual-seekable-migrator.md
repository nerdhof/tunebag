# 08: Manual Cache seekable migrator

**What to build:** A throwaway operator tool that walks a given `music_dir`, remuxes non-seekable Files with the same remux path as fill, and deletes `*.tunebag-seekable` sidecars. Runnable on Mac and on Android Cache (adb/host ffmpeg or debug MediaMuxer invoke). Delete the tool after dogfood Caches are converted.

**Blocked by:** 07 — Seekable File at Cache fill

**Status:** ready-for-agent

- [ ] Migrator walks `music_dir`, remuxes non-seekable, deletes sidecars
- [ ] Shares fill remux logic (no third remux implementation)
- [ ] Short operator notes for Mac + Android (adb/host or debug invoke)
- [ ] Marked throwaway; cleanup ticket is 09 / post-dogfood delete
