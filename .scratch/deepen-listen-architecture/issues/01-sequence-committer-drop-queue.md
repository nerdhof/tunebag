# 01: SequenceCommitter owns Drop and Queue

**What to build:** Drop and Queue run through one SequenceCommitter module (validate → trim/place → fillup commit spine → prune → request fill). Queue refuses the mesh **Current Release**, same as Drop.

**Blocked by:** None (can start immediately)

**Status:** ready-for-agent

- [ ] SequenceCommitter exists as the single owner of Drop and Queue end-to-end
- [ ] Queue refuses mesh **Current Release** (not only local Playback current on that Intent)
- [ ] Existing Drop / Queue behaviour and tests still pass; new/extended coverage for the mesh-Current refuse
- [ ] Call sites no longer reimplement the Drop/Queue commit spine
