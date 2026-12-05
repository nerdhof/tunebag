# 02: Soft path — all view-notice sections through the store

**What to build:** View notices and SSE connect/reconnect full refresh enter ViewSnapshotStore as soft refresh for every companion view section (`mixes`, `playlog`, `intents`, `peers`, `cache`, `activity`, `pairing_session`, `player`). Surfaces still paint from store-driven snapshots; soft refresh preserves in-progress editors (focusInside). Contract tests assert notice → store soft intake for these sections.

**Blocked by:** 01: ViewSnapshotStore facade + facade tests

**Status:** ready-for-agent

- [ ] Every UIViewSection notice path refreshes through the store as soft
- [ ] Connect/reconnect performs one full multi-section soft refresh through the store
- [ ] Soft refresh does not force-remount focused editors
- [ ] Companion contract scans require store soft intake on the notice path (not only legacy refresh ownership)
