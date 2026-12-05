# 03: Hard path — mutation refresh through the store

**What to build:** User mutation refreshes (annotate, Intent verbs, playback, Queue, Drop, and other existing hard refresh call sites) enter ViewSnapshotStore as hard refresh for the same sections they affect today. Soft vs hard intent is explicit on the facade; surface adapters still own DOM remount / focusInside decisions.

**Blocked by:** 02: Soft path — all view-notice sections through the store

**Status:** ready-for-agent

- [ ] Post-mutation refreshes use hard intake via the store for the sections they already refresh
- [ ] Soft (notice) and hard (mutation) paths remain distinguishable to adapters
- [ ] Store still does not own DOM; adapters decide remount vs preserve editor
- [ ] Contract scans that asserted forced mutation refresh still pass against store-mediated hard intake
