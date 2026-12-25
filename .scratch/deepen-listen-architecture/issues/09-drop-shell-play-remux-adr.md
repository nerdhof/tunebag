# 09: Drop Shell play-time remux + seekable ADR

**What to build:** Shell decode no longer remuxes or manages seekable sidecars. Product path is fill-only seekable **File**. Record an ADR. Operator has run ticket 08 on dogfood Mac and Droid Caches before shipping this removal.

**Blocked by:** 07 — Seekable File at Cache fill; 08 — Manual Cache seekable migrator

**Status:** ready-for-agent

- [ ] Shell `DecodePort.load` / seekable helpers no longer remux or write sidecars
- [ ] Remux busy overlay / play-time remux UX removed or inert
- [ ] ADR: File in Cache is seekable; remux at fill; refuse non-seekable commit; legacy = manual migrator; no play-time remux
- [ ] CONTEXT / UI-ACTIONS aligned if needed; throwaway migrator deleted after dogfood conversion (or follow-up chore noted)
