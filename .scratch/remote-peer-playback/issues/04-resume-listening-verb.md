# 04: Resume listening verb (peer + local)

**What to build:** From a paused mesh Current, remote Play and local paused-resume both resume that same Current on this Device via one Device core verb (`resumeListening`): mode becomes `playing`, peers are asked to yield, and the verb refuses when there is no Current or mode is not `paused`. Peer pause and resume go through the same locked Listen path with journal hold; peer playhead uses that lock path without hold. Play intent and non-paused ▶ paths stay as they are. Decode remains Shell-side after a successful arm.

**Blocked by:** None (can start immediately)

**Status:** resolved

- [x] `resumeListening` resumes mesh Current when mode is `paused` and refuses otherwise
- [x] Peer `POST /api/player/play` and bridge `peerPlay` call `resumeListening` (not Play intent / bare begin-transport)
- [x] Shell paused-resume (ListenAction resume / toolbar·row when paused on Current) calls `resumeListening` instead of begin-transport / playMix
- [x] Peer pause and resume use journal hold; peer playhead shares the Listen lock without hold
- [x] Yield on takeover remains local-only pause (no mesh `paused` from yield)
- [x] Existing remote pause/play/playhead tests updated; local paused-resume covered at the invoke / Listen seam

## Comments

- Grilled from architecture review candidates 1 (+ transport hold parity). Resume ≠ Play intent (remote-peer-playback product spec).

## Answer

- `a51cee7` core: `resumeListening` (invoke + Peer `POST /api/player/play`), Journal hold for Peer pause/play.
- `88f4eb5` Shell: paused ▶ goes through `resumeListening`; live peer playhead kept on takeover.

Behaviour notes:

- Resume also refuses without a local File, or with no Intent that can hold the Current.
- Resume starts at the paused Playhead at any age (the ten-minute auto-resume gate stays for stopped / idle).
- The Journal hold has no dedicated test (not observable at the confirmed seams).
