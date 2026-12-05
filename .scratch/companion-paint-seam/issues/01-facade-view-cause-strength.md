# 01: Facade — typed view causes + required apply strength

**What to build:** ViewSnapshotStore publishes typed `view` causes (`pending` | `replaceSoft` | `replaceHard` | `patch`) and requires soft/hard strength on confirmed section replace. Existing soft/hard refresh and pending/patch paths keep working; companions pass strength at every apply. Facade tests lock the new interface. Paint behavior is unchanged this ticket (still refresh-driven DOM).

**Blocked by:** None (can start immediately).

**Status:** resolved

- [x] `applySection` requires `{ strength: "soft" | "hard" }` with no silent default; publishes `replaceSoft` or `replaceHard`
- [x] `setPending` / `dropPending` publish `cause: "pending"`; `patchSection` publishes `cause: "patch"`
- [x] `view` events carry `{ type: "view", cause, section, view, entityId? }` as locked in the spec
- [x] All live apply call sites pass strength so soft notice and hard mutation refresh still function
- [x] Facade unit tests cover required strength, each cause, pending clear-on-apply, and patch-does-not-clear-pending — without DOM assertions

## Comments

- Landed: required `applySection` strength → `replaceSoft`/`replaceHard`; pending/patch causes; all `app.js` apply sites pass strength from soft/hard/`force`; facade node tests extended. Paint still refresh-driven (issue 02). Cache-bust `app.js?v=117`.
