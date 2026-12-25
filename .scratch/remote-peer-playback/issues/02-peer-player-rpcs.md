# 02: Peer playhead / pause / play / mark-played / skip RPCs

**What to build:** Trusted peer listener routes for live playhead, pause (publish mode), play (`resumeListening`), mark-played, and hard skip. Short-timeout (~1.5s) outbound client + bridge methods `peerPlayhead` / `peerPause` / `peerPlay` / `peerMarkPlayed` / `peerSkip`.

**Blocked by:** 01

**Status:** resolved

- [x] `GET /api/player/playhead` → live mix/position/playing/mode
- [x] `POST /api/player/pause` → local `pause` (Events)
- [x] `POST /api/player/play` → `resumeListening` path (yields others)
- [x] `POST /api/player/mark_played` → `mark_played_and_continue` on the speaker
- [x] `POST /api/player/skip` → hard `skip` on the speaker
- [x] Outbound client uses ~1.5s timeout; bridge methods take `deviceId`
- [x] Mock-peer tests cover success and fail-fast timeout

## Acceptance

From Device B, `peerPause` on A pauses A’s decode and mesh mode becomes `paused`. `peerPlayhead` returns A’s live position within ~1.5s or errors without hanging. `peerMarkPlayed` / `peerSkip` retire Current and settle next on A (advance stays on the Listening peer, not a local takeover on B).
