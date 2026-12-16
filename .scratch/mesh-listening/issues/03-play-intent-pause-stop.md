# 03: Play intent + Pause / Stop Listening mode

**What to build:** **Play intent** and Playlog row ▶ make the Focused Intent’s head the mesh **Current Release** and start audible play on this Device (pull first complete local File to Sequence front when needed; else Current = Sequence[0] stopped with not-local message). Pause and Stop update mesh **Listening mode** (Stop keeps Current, playhead 0). Peer yield on audible Play; Focus still never yields. Decoder stays local.

**Blocked by:** 01 — Mesh listening Events + Catalog projection

**Status:** resolved

- [x] **Play intent** sets Current from Focus (local-File pull-to-front / stopped-if-missing), mode `playing`, peer yield
- [x] Row ▶ moves Release to Focused Sequence[0], sets Current, plays, yield
- [x] Pause → mode `paused` (playhead kept); Stop → mode `stopped`, playhead 0, Current kept
- [x] Shell play / pause / stop and Intents “play” path use Play intent (not old Switch-only conflation)
- [x] Automated tests: Play intent + pause/stop mesh mode; yield still fail-open

## Acceptance

Focus Techno (no play) leaves Jazz Current alone. Play intent on Techno → Current becomes Techno head (or first local), this Device audible, peers yield. Pause/Stop show the same mode on a synced Peer’s Playlog/player chrome; Stop resumes from 0:00 on next Play.

## Comments

- **2026-12-16:** Resolved in `5db20f2` (core) + `38f86ef` (Shell). Rust: new `playIntent {intentId?, mixId?}` verb. Target = first complete local File in the Focused Sequence, pulled to Sequence[0] via place+fillup (works with zero device hours); nothing local = Current Sequence[0], mode `stopped`, reply carries a `message` and this Device stops decoding. Appends `current_release_set` + `listening_mode_set` (only when they differ), then peer yield (fail-open). Given `intentId` also becomes Focus when it differs (so the Intents play path needs no separate focus call). `mixId` = row ▶ (needs local File; refuses rejected / Played / Skipped / non-matching; refuses before any Event). `beginTransport` (Shell resume / advances) now mirrors Current + `playing`; `pause` -> `paused` (playhead kept); `stop` -> `stopped`, playhead 0, Current + Focus kept; natural end / Mark played with nothing next -> `stopped` (interim; ticket 04 reshapes advances). **Peer yield pauses locally only and never writes the mesh mode** (otherwise the yielded Device's later `paused` would beat the new speaker's `playing`). `playerState` adds `listening_mode`, `focused_intent_id` and falls back to the mesh Current when nothing is armed locally. Shell: Playlog Play now, upcoming row ▶ and Intents play path call `playIntent` (core arms transport; Shell only decodes: `_loadAndPlay(armCore: false)`); not-local message surfaces as `lastError` / snackbar. Past-row ▶ stays `playMix` (ticket 05 Previous-restore). Tests: `crates/tunebag-core/tests/play_intent.rs` (21), `peer_yield.rs` (+2: yield on Play intent, Focus never yields, fail-open), invoke matrix + README row, Shell `playlog_controller_test` / `shell_playback_controller_test`. Known gaps: Pause/Stop on a Device that is not the local speaker does not make the speaker Device pause (decode is local; mesh mode is display-only until a follow-up); Python escape hatch not given the verb; 4 pre-existing Shell failures (`playlog_scroll_test`, `review_fix_test`) unchanged. Intents button still labelled "Switch to intent" (ticket 06 naming).
