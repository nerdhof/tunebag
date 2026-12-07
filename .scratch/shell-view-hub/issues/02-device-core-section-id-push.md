# 02: Device core section-id push (host → Shell)

**What to build:** Listeners’ Shell process receives coalesced **section-id invalidation** from Device **ViewNoticeBus** over the Device core host bridge (same section set as companion notices: mixes, playlog, intents, peers, cache, activity, pairing_session, player). Pushes carry ids only—not Catalog payloads. Existing snapshot and mutate invokes keep working. Verifiable without Flutter surface cutover.

**Blocked by:** 01 (CONTEXT + UI-ACTIONS: ShellViewHub vocabulary)

**Status:** resolved

- [x] Local Catalog mutation marks surface as section ids on the shell-host → Dart (or test) subscriber
- [x] Peer-style / foreign Catalog change path also surfaces section ids through the same push seam
- [x] Notices are coalesced; payloads are section ids only (no Event/Catalog dump)
- [x] Bridge/Device core tests lock the push seam; snapshot/mutate invokes unchanged

## Answer

Python bridge seam shipped: `DeviceCoreApi.subscribe_section_ids(cb)` (ids only, over `ViewNoticeBus`) and `device_shell_host.bridge_subscribe_notices(cb)`, where `cb` gets JSON `{"section": "<id>"}` per coalesced notice. Local mutations (`mixRate`, `mixTag`) and Peer ingest (one coalesced `mixes` per sync pass) both surface through the same seam. Subscriptions are cut on `bridge_stop`/`stop_shell_host`. Snapshot/mutate invokes are unchanged (locked by test). Also bounded `ViewNoticeBus._drained` (deque, 1024) so a never-draining subscriber cannot leak.

Tests: `tests/test_device_shell_host_notice_push.py` (8). Existing device-core, notice-bus, SSE and docs-contract suites unchanged-green except 2 pre-existing failures on the integrate tip (`test_last_heard_rising_edge_still_notifies_mixes_and_history`, `test_peer_last_heard_ingest_emits_mixes_and_play_history`).

**Not done (out of scope for this ticket, needs a follow-up):** native EventChannel / C-embed callback export (`PythonEmbed.h`, Swift/Kotlin/C++ plugins) and Rust `tunebag-core` parity. The Python seam is what those must call; the native thread hop to the platform thread is documented in the `bridge_subscribe_notices` docstring.

Branch: `ticket/shell-view-hub-02-section-id-push` · tip `4c14b13f5706764339def14353cafece269243f2` · worktree `/Users/wabu/pro/tunebag-wt-svh-02`
