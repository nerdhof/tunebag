# 08: Manual Cache seekable migrator

**What to build:** A throwaway operator tool that walks a given `music_dir`, remuxes non-seekable Files with the same remux path as fill, and deletes `*.tunebag-seekable` sidecars. Runnable on Mac and on Android Cache (adb/host ffmpeg or debug MediaMuxer invoke). Delete the tool after dogfood Caches are converted.

**Blocked by:** 07 — Seekable File at Cache fill

**Status:** resolved

- [x] Migrator walks `music_dir`, remuxes non-seekable, deletes sidecars
- [x] Shares fill remux logic (no third remux implementation)
- [x] Short operator notes for Mac + Android (adb/host or debug invoke)
- [x] Marked throwaway; cleanup ticket is 09 / post-dogfood delete

## Comments

Merged onto `integrate/deepen-listen-architecture` in `79e50c2` (`--no-ff`; ticket tip `4915f88`, ticket commit `1ff36f5`).

- Gist: `seekable_migrate` walks `music_dir`, remuxes every non-seekable (fragmented) MP4 through the fill remux (`media_remux.rs`, host `ffmpeg`), and deletes `*.tunebag-seekable` sidecars. No third remux implementation. Android path: `scripts/migrate_seekable_android.sh` pulls each File over adb, remuxes on the Mac, pushes back, then deletes sidecars. Example: `examples/migrate_seekable.rs`. Operator notes: `crates/tunebag-core/README.md` ("Seekable migrator (throwaway)").
- Merge was conflict-free. Post-merge `cargo test -p tunebag-core --test seekable_migrate`: 5/5 pass.
- ⚠️ Operator risk: on Mac, `music_dir` may be all of `~/Music` (a shared folder). The migrator rewrites every fragmented MP4 under it in place, not only Tunebag's. Clone first (`cp -Rc ~/Music /tmp/Music.bak`) before running it.
- Android: the device Cache must be in shared media (`/sdcard/Android/media/dev.tunebag.shell/music`) before running; app-private storage is unreachable via adb. Quit Shell first (the script force-stops it).
