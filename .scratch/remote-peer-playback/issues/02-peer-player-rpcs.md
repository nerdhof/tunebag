# 02: Peer playhead / pause / play RPCs

**What to build:** Trusted peer listener routes for live playhead, pause (publish mode), and play (`begin_transport`). Short-timeout (~1.5s) outbound client + bridge methods `peerPlayhead` / `peerPause` / `peerPlay`.

**Blocked by:** 01

**Status:** resolved

- [x] `GET /api/player/playhead` → live mix/position/playing/mode
- [x] `POST /api/player/pause` → local `pause` (Events)
- [x] `POST /api/player/play` → `begin_transport` path (yields others)
- [x] Outbound client uses ~1.5s timeout; bridge methods take `deviceId`
- [x] Mock-peer tests cover success and fail-fast timeout

## Acceptance

From Device B, `peerPause` on A pauses A’s decode and mesh mode becomes `paused`. `peerPlayhead` returns A’s live position within ~1.5s or errors without hanging.
