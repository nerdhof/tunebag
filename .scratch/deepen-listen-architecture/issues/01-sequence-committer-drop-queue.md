# 01: SequenceCommitter owns Drop and Queue

**What to build:** Drop and Queue run through one SequenceCommitter module (validate → trim/place → fillup commit spine → prune → request fill). Queue refuses the mesh **Current Release**, same as Drop.

**Blocked by:** None (can start immediately)

**Status:** resolved

- [x] SequenceCommitter exists as the single owner of Drop and Queue end-to-end
- [x] Queue refuses mesh **Current Release** (not only local Playback current on that Intent)
- [x] Existing Drop / Queue behaviour and tests still pass; new/extended coverage for the mesh-Current refuse
- [x] Call sites no longer reimplement the Drop/Queue commit spine

## Comments

- Merged into `integrate/deepen-listen-architecture` as `0f879fd` (`merge: ticket 01 SequenceCommitter Drop/Queue`, `--no-ff`; ticket commit `d324293`). Gist: `sequence_committer.rs` owns Drop and Queue; Queue refuses the mesh Current Release. Follow-up `9a4649b` fixes a CacheFill/Journal lock-order deadlock found while testing.
- Open: `tests/peer_yield.rs` and `tests/previous_restore.rs` fail intermittently ("mix has no local file"; 12/30 and 10/30 runs on the fixed tree). Cause and baseline not yet established.
