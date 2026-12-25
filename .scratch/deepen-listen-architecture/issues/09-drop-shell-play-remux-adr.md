# 09: Drop Shell play-time remux + seekable ADR

**What to build:** Shell decode no longer remuxes or manages seekable sidecars. Product path is fill-only seekable **File**. Record an ADR. Operator has run ticket 08 on dogfood Mac and Droid Caches before shipping this removal.

**Blocked by:** 07 — Seekable File at Cache fill; 08 — Manual Cache seekable migrator

**Status:** resolved

- [x] Shell `DecodePort.load` / seekable helpers no longer remux or write sidecars
- [x] Remux busy overlay / play-time remux UX removed or inert
- [x] ADR: File in Cache is seekable; remux at fill; refuse non-seekable commit; legacy = manual migrator; no play-time remux
- [x] CONTEXT / UI-ACTIONS aligned if needed; throwaway migrator deleted after dogfood conversion (or follow-up chore noted)

## Comments

Code and ADR-0018 done on `ticket/deepen-listen-09-drop-shell-play-remux-adr`.

Merged onto `integrate/deepen-listen-architecture` in `7322744` (`--no-ff`; ticket tip `018a03a`). Conflict-free.

- Gist: Shell no longer remuxes or writes `.tunebag-seekable` sidecars. Removed `seekable_audio.dart`, `SeekableAudioRemux.kt`, and the remux overlay and their tests; `just_audio_decode_port.dart` now only loads the File. Added `just_audio_decode_port_load_test.dart`. ADR-0018 recorded; `CONTEXT.md` and core README aligned. Core untouched.
- ✅ **Dogfood migrator (08) confirmed** (operator, 2026-12-25): run on Mac and Droid Caches. Gate closed.
- ⚠️ Mac risk (inferred from code, not observed): fill looks for `ffmpeg` only in `TUNEBAG_FFMPEG` / `PATH`. A Finder-launched Shell does not inherit Homebrew `PATH`, so fragmented sources may fail to fill there.
- Follow-up chore: delete the throwaway migrator (`src/seekable_migrate.rs` + `lib.rs` lines, `examples/migrate_seekable.rs`, `tests/seekable_migrate.rs`, `scripts/migrate_seekable_android.sh`, README section).
