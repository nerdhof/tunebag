# 02: Device core section-id push (host → Shell)

**What to build:** Listeners’ Shell process receives coalesced **section-id invalidation** from Device **ViewNoticeBus** over the Device core host bridge (same section set as companion notices: mixes, playlog, intents, peers, cache, activity, pairing_session, player). Pushes carry ids only—not Catalog payloads. Existing snapshot and mutate invokes keep working. Verifiable without Flutter surface cutover.

**Blocked by:** 01 (CONTEXT + UI-ACTIONS: ShellViewHub vocabulary)

**Status:** ready-for-agent

- [ ] Local Catalog mutation marks surface as section ids on the shell-host → Dart (or test) subscriber
- [ ] Peer-style / foreign Catalog change path also surfaces section ids through the same push seam
- [ ] Notices are coalesced; payloads are section ids only (no Event/Catalog dump)
- [ ] Bridge/Device core tests lock the push seam; snapshot/mutate invokes unchanged
