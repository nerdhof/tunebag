# 04: macOS play loop (decode + media session + Playlog)

**What to build:** End-to-end listening in the macOS Shell: Flutter decodes local Files from core, OS media session / Now Playing / media keys drive Play/Pause/Skip/Previous/Seek with Tunebag Skip and previous-File cushion semantics, Playlog shows current/past/upcoming with basic listen actions, and playhead / Played / Skip land via the Device core API.

**Blocked by:** 03 (macOS Flutter Shell host)

**Status:** resolved

- [x] Listener can play/pause/seek a cached Release from the Shell Playlog
- [x] Media keys / Now Playing reflect title/artist/artwork and control playback
- [x] Headset/OS next maps to Tunebag Skip; previous uses previous-File cushion rules
- [x] Playhead / Played / Skip are visible in Catalog/Event outcomes via core (not a side UI-only state)

## Answer

Shell orchestrates decode + OS media session; Playlog tab drives play/pause/seek/skip via `DeviceCoreApi` playback verbs and `bridge_invoke`. Flutter: `ShellPlaybackController`, `PlaylogScreen`, macOS Now Playing channel. Python: `device_core_api` playhead/listen routes, `device_shell_host` dispatch. Tests: `tests/test_device_core_api.py`, `tests/test_device_shell_host.py`, `apps/shell/test/*playback*`.

- Ticket: `ticket/native-client-04-macos-play-loop` @ `8c2ed96`
- Integrated on: `integrate/native-client` @ `88b1604` (merge commit)

## Comments

- Media keys / Now Playing checklist item was premature: production macOS still used `DesktopMediaSessionPort` stub until ticket **15** (`AudioServiceMediaSessionPort` on macOS).