# 09: Drop Shell play-time remux + seekable ADR

**What to build:** Shell decode no longer remuxes or manages seekable sidecars. Product path is fill-only seekable **File**. Record an ADR. Operator has run ticket 08 on dogfood Mac and Droid Caches before shipping this removal.

**Blocked by:** 07 — Seekable File at Cache fill; 08 — Manual Cache seekable migrator

**Status:** ready-for-agent

- [ ] Shell `DecodePort.load` / seekable helpers no longer remux or write sidecars
- [ ] Remux busy overlay / play-time remux UX removed or inert
- [ ] ADR: File in Cache is seekable; remux at fill; refuse non-seekable commit; legacy = manual migrator; no play-time remux
- [ ] CONTEXT / UI-ACTIONS aligned if needed; throwaway migrator deleted after dogfood conversion (or follow-up chore noted)

## Comments

Code and ADR-0018 done on `ticket/deepen-listen-09-drop-shell-play-remux-adr`.

- ⚠️ **Release gate, not yet confirmed:** run the ticket 08 migrator on the dogfood Mac and Droid Caches before this merges to `main` or ships. Without it, legacy fragmented Files are no longer repaired on play.
- ⚠️ Also check on the dogfood Mac: fill looks for `ffmpeg` only in `TUNEBAG_FFMPEG` / `PATH`, and nothing in the repo adds Homebrew to a Finder-launched Shell's `PATH`, so fragmented sources would likely fail to fill there. Inferred from code, not observed.
- Follow-up chore (after that run): delete the throwaway migrator (`src/seekable_migrate.rs` + `lib.rs` lines, `examples/migrate_seekable.rs`, `tests/seekable_migrate.rs`, `scripts/migrate_seekable_android.sh`, README section).
