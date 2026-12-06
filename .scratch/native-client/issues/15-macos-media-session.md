# 15: macOS Now Playing / media keys via audio_service

**What to build:** Wire macOS Shell production media session to `AudioServiceMediaSessionPort` (same Darwin path as iOS) so Control Center, media keys, and Bluetooth AVRCP drive Play/Pause/Skip/Previous with Tunebag semantics. Retire the production use of `DesktopMediaSessionPort` (keep as test shim). Also advertise skip controls on Linux/Windows `setPlaybackState` for parity.

**Blocked by:** 04 (macOS play loop scaffold)

**Status:** resolved

- [x] `production_media_session_port` routes macOS to `AudioServiceMediaSessionPort.create()`
- [x] Linux/Windows `setPlaybackState` includes skip previous/next controls
- [x] Packaging contract asserts macOS AudioService routing
- [x] Ticket 04 comment notes media-keys claim was premature until this ticket

## Answer

Production macOS uses `AudioServiceMediaSessionPort` (with Android/iOS). `DesktopMediaSessionPort` remains test/smoke only. Linux/Windows handler + port advertise skip prev/next. Contract: `test_production_media_session_port_routes_macos_to_audio_service`.

- Integrated on: `integrate/native-client` @ `a34f73d` (direct commit; ticket branch N/A)
