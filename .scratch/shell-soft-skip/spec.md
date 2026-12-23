Status: ready-for-human

# Soft skip, resume age, seekbar markers

## Problem Statement

Play always resumes from the stored Playhead no matter how old it is, Skip always retires the whole Release, and the Player seekbar only shows thin track ticks — so long Mixes and Albums are awkward to navigate from the UI or OS media keys, and stale resume points surprise listeners.

## Solution

Age-gate auto-resume at 10 minutes (stale Playhead becomes a bookmark). Make every first Skip soft (bookmark / next track / +5 min) with a 3s double-Skip hard advance. Show blue `[` track markers and a green bookmark marker on the seekbar with hover/click labels then seek. One Shell policy path for Player UI and system media.

## User Stories

1. As a listener, I want Play to resume a Playhead only when it is at most 10 minutes old, so that week-old positions do not dump me mid-song.
2. As a listener, I want a stale Playhead kept as a bookmark, so that I can still jump to it on purpose.
3. As a listener, I want Skip in the first 10 seconds (when a bookmark exists) to seek to that bookmark, so that abandon-then-reopen still reaches where I left off.
4. As a listener on a multi-track Album, I want Skip to seek to the next track, so that I can leave one song without retiring the Album.
5. As a listener on a Mix (or last Album track with room), I want Skip to seek +5 minutes, so that long Releases are skimmable.
6. As a listener, I want a second Skip within 3 seconds to hard-Skip the Release, so that “really leave” still works from the same control.
7. As a listener, I want OS media Next to follow the same soft/hard rules as the Player Skip button.
8. As a listener, I want blue `[` markers at Album track starts and a green `[` at the bookmark, so that structure and the old seekhead are visible.
9. As a listener, I want hover or a first click on a marker’s hit area to show the track title (or MM:SS for the bookmark), and a second click to seek there.

## Out of Scope

- Changing sticky Skip Event semantics or mesh advance once hard Skip runs
- Per-track Reject / Played
- Restoring companion rotated titles above the rail
- Changing the 15-minute mid-play playhead throttle

## Acceptance Criteria

- [x] Auto-resume uses playhead only when `updated_at` age ≤ 600s; else start at 0 with bookmark exposed
- [x] `player_state` includes `bookmark_seconds` when stale; idle `position_seconds` is age-gated
- [x] Soft Skip (UI + OS) then 3s-armed hard Skip as specified
- [x] Seekbar shows blue track + green bookmark `[` markers with label then seek
- [x] Rust + Dart tests cover resume age, soft skip branches, and marker hit/seek
- [x] `docs/UI-ACTIONS.md` documents the new Skip / resume behaviour
