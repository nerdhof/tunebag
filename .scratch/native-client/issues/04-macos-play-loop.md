# 04: macOS play loop (decode + media session + Playlog)

**What to build:** End-to-end listening in the macOS Shell: Flutter decodes local Files from core, OS media session / Now Playing / media keys drive Play/Pause/Skip/Previous/Seek with Tunebag Skip and previous-File cushion semantics, Playlog shows current/past/upcoming with basic listen actions, and playhead / Played / Skip land via the Device core API.

**Blocked by:** 03 (macOS Flutter Shell host)

**Status:** ready-for-agent

- [ ] Listener can play/pause/seek a cached Release from the Shell Playlog
- [ ] Media keys / Now Playing reflect title/artist/artwork and control playback
- [ ] Headset/OS next maps to Tunebag Skip; previous uses previous-File cushion rules
- [ ] Playhead / Played / Skip are visible in Catalog/Event outcomes via core (not a side UI-only state)
