# 03: Play intent + Pause / Stop Listening mode

**What to build:** **Play intent** and Playlog row ▶ make the Focused Intent’s head the mesh **Current Release** and start audible play on this Device (pull first complete local File to Sequence front when needed; else Current = Sequence[0] stopped with not-local message). Pause and Stop update mesh **Listening mode** (Stop keeps Current, playhead 0). Peer yield on audible Play; Focus still never yields. Decoder stays local.

**Blocked by:** 01 — Mesh listening Events + Catalog projection

**Status:** ready-for-agent

- [ ] **Play intent** sets Current from Focus (local-File pull-to-front / stopped-if-missing), mode `playing`, peer yield
- [ ] Row ▶ moves Release to Focused Sequence[0], sets Current, plays, yield
- [ ] Pause → mode `paused` (playhead kept); Stop → mode `stopped`, playhead 0, Current kept
- [ ] Shell play / pause / stop and Intents “play” path use Play intent (not old Switch-only conflation)
- [ ] Automated tests: Play intent + pause/stop mesh mode; yield still fail-open

## Acceptance

Focus Techno (no play) leaves Jazz Current alone. Play intent on Techno → Current becomes Techno head (or first local), this Device audible, peers yield. Pause/Stop show the same mode on a synced Peer’s Playlog/player chrome; Stop resumes from 0:00 on next Play.
