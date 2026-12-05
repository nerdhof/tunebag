# 03: Contracts — require view paint, forbid dual pending chrome

**What to build:** Companion static contracts encode the closed paint seam: surfaces subscribe to `view` for paint, refresh-only subscribe is not the sole binding, and mark/reconcile dual pending chrome cannot return. Soft/hard refresh intake remains store-mediated. Facade tests from 01 plus these contracts are green together on the landed cutover.

**Blocked by:** 02: Close paint seam — view-driven paint + delete dual pending chrome

**Status:** ready-for-agent

- [ ] Contracts require `view` subscription wiring for view-notice paint sections
- [ ] Contracts forbid refresh-only subscribe as the sole surface binding for those sections
- [ ] Contracts forbid mark/reconcile (and equivalent) dual pending chrome helpers
- [ ] Soft notice and hard mutation intake via the store still asserted where those contracts already lived
- [ ] Replace-don’t-layer: no leftover scans that encode the old refresh-paint or imperative pending ownership
