# 05: retained_previous on playerState for ◀

**What to build:** Device core exposes the Previous cushion target on `playerState` so Shell ◀ can Previous-restore (or restart) without re-pulling the full Playlog and scanning offsets for `retained_previous`.

**Blocked by:** None (can start immediately)

**Status:** ready-for-agent

- [ ] `playerState` exposes cushion / retained-previous info needed for ◀
- [ ] Shell media Previous uses `playerState` only (no Playlog pull/scan for cushion)
- [ ] Previous-restore and restart-at-0 behaviour unchanged
- [ ] Coverage for cushion present vs absent
