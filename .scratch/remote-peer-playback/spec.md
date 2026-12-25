Status: resolved (01–04)

# Remote peer playback status and control

## Problem Statement

Mesh Listening mode (`playing` | `paused` | `stopped`) replicates on the Event log, and Play yields peers so only one Device is audible — but peers cannot name which Device owns the mode, have no live playhead (Events are un-nudged and mid-play commits are ~15 minutes), and cannot remotely pause/resume that Device. The Shell has no “playing on …” chrome or remote transport control.

## Solution

Project the winning `listening_mode_set` Event author as `listening_device_id` (plus Device display name). Add short-timeout peer RPCs for live playhead, pause, and play. Shell reuses the seekbar label strip for remote status and swaps the Stop chip for a blue remote Pause/Play when the mesh mode is owned by another Device and local decode is idle.

## User Stories

1. As a listener on my phone while the Mac is playing, I want the seekbar label strip to show `playing on Mac` so I know where audio is.
2. As that listener, I want a blue Pause (Stop slot) that synchronously pauses the Mac, then a blue Play that resumes it.
3. As a listener who taps the large local Play, I still want local takeover (existing yield-on-play).
4. As a listener when the peer is unreachable, I still want Event-based status text, and control taps must fail fast (~1.5s) without hanging.

## Implementation Decisions

- Tracker: this directory; tickets `01`–`04` (resolved). Follow-on `04` deepened remote Play into shared `resumeListening` (peer + local paused-resume; hold on mutate).
- Audible Device = author of the LWW-winning `listening_mode_set` (no new Event type). Keep author for `stopped` too; UI ignores it when not playing/paused.
- Peer routes (trusted mTLS, same as yield): `GET /api/player/playhead`, `POST /api/player/pause`, `POST /api/player/play`. Outbound uses ~1.5s timeout (not 10s Event-pull `IO_TIMEOUT`).
- Shell: status in seekbar `_labelStripHeight` strip; seek-time preview still wins on hover; seek read-only while remote-owned; no remote seek/skip.

## Testing Decisions

- Projection / DTO: mode author appears on `playerState` / `playlog` after play/pause/stop.
- Mock peer: playhead returns live position; remote pause publishes `paused`; remote play resumes and yields.
- Shell widget tests for label-strip status and Stop-slot swap when remote.

## Out of Scope

- Live decode ticks in the Event log
- Remote seek / skip / mark-played
- Changing yield-on-play semantics
- Separate status row under the player
