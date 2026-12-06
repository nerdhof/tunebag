# 04: Docs — UI-ACTIONS + CONTEXT alignment

**What to build:** Companion reactivity docs match the closed paint seam: typed `view` causes, required apply strength, refresh = fetch-only, view = paint, paint modes (including soft+focus `pendingOnly`), and no dual pending chrome. CONTEXT ViewSnapshotStore wording is sharpened if it still reads aspirational. Native-client role stays documented without treating interim paint helpers as an SDK.

**Blocked by:** 03: Contracts — require view paint, forbid dual pending chrome (landed)

**Status:** ready-for-human

- [x] UI-ACTIONS reactivity rules describe typed view causes, required apply strength, and view-driven paint modes
- [x] Docs state refresh handlers fetch/apply only and surfaces paint from merged view events
- [x] Dual pending chrome / reconcile-as-owner is not described as current behavior
- [x] CONTEXT ViewSnapshotStore entry matches the landed hub role (including cause/strength if glossary-visible)
- [x] No second Catalog or Event-log fold implied for the companion

## Comments

- Updated `docs/UI-ACTIONS.md` Backend ↔ UI + Reactivity (typed `view` causes, required apply strength, refresh=fetch/apply only, view=paint modes including soft+focus `pendingOnly`, no dual pending chrome; native-client contract without paint SDK). Sharpened `CONTEXT.md` ViewSnapshotStore glossary + Boundaries (subscribe / view-driven paint; cause/strength). Issue 03 contract suite left for its own landing.
