# 04: Docs — UI-ACTIONS + CONTEXT alignment

**What to build:** Companion reactivity docs match the closed paint seam: typed `view` causes, required apply strength, refresh = fetch-only, view = paint, paint modes (including soft+focus `pendingOnly`), and no dual pending chrome. CONTEXT ViewSnapshotStore wording is sharpened if it still reads aspirational. Native-client role stays documented without treating interim paint helpers as an SDK.

**Blocked by:** 03: Contracts — require view paint, forbid dual pending chrome

**Status:** ready-for-agent

- [ ] UI-ACTIONS reactivity rules describe typed view causes, required apply strength, and view-driven paint modes
- [ ] Docs state refresh handlers fetch/apply only and surfaces paint from merged view events
- [ ] Dual pending chrome / reconcile-as-owner is not described as current behavior
- [ ] CONTEXT ViewSnapshotStore entry matches the landed hub role (including cause/strength if glossary-visible)
- [ ] No second Catalog or Event-log fold implied for the companion
