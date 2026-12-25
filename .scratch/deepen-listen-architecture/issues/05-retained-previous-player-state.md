# 05: retained_previous on playerState for ◀

**What to build:** Device core exposes the Previous cushion target on `playerState` so Shell ◀ can Previous-restore (or restart) without re-pulling the full Playlog and scanning offsets for `retained_previous`.

**Blocked by:** None (can start immediately)

**Status:** resolved

- [x] `playerState` exposes cushion / retained-previous info needed for ◀
- [x] Shell media Previous uses `playerState` only (no Playlog pull/scan for cushion)
- [x] Previous-restore and restart-at-0 behaviour unchanged
- [x] Coverage for cushion present vs absent

## Comments

- Merged into `integrate/deepen-listen-architecture` as `df3c784` (`merge: ticket 05 retained_previous on playerState`, `--no-ff`; ticket commit `6088476`). Gist: `playerState.retained_previous` (from `playlog.rs`); Shell ◀ uses playerState only.
