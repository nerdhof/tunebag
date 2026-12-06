# 02: Close paint seam — view-driven paint + delete dual pending chrome

**What to build:** Every view-notice section paints only from ViewSnapshotStore’s merged confirmed+pending view. Refresh handlers fetch and apply/patch only; a `view` subscriber owns all DOM via section paint with `full` | `pendingOnly` modes (pending → pendingOnly; replaceHard → full; replaceSoft + focusInside → pendingOnly else full; patch → full). Intent expand/collapse paints from the merged intents view. Rate star pending syncs from the store. Mark/reconcile/immediate Drop class dual chrome is deleted. Single cutover for all sections; no feature-flag dual path.

**Blocked by:** 01: Facade — typed view causes + required apply strength

**Status:** ready-for-human

- [x] Refresh paths for all view-notice sections perform fetch + apply/patch only (no DOM in the fetch path)
- [x] Each section’s `view` subscriber paints from the merged view with the locked mode mapping
- [x] Soft+focus preserves editors via `pendingOnly`; hard replace full-paints even when focused
- [x] Pending-only updates never full-remount; Rate / Reject / Un-reject / Drop chrome come from store→paint only
- [x] Intent expand/collapse paints from merged intents view; session expand state stays outside the store
- [x] Mark/reconcile/immediate Drop pending class helpers are gone; no parallel pending chrome remains

## Comments

- Landed cutover in `app.js`: `bindViewSnapshotStoreSurfaces` handles `view` + `refresh`; `viewPaintMode` / `paintViewSection` / per-section `paint*`; refresh*Now fetch+apply/patch only. Deleted mark/reconcile/immediate Drop class helpers; Rate syncs via `syncPendingFromStore`. Intent expand uses `getView("intents")`. Cache-bust `app.js?v=118`. Static contracts retargeted for green (paint vs refresh split); forbid-helper suite + docs remain tickets 03/04. Pre-existing last_heard notice failures still red on main.
