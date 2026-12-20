Status: resolved

# Shell device library + cookies (Peers tab)

## Problem Statement

Listeners want a Finder-friendly music tree, a configurable audio root separate from bag identity (sqlite/tls), and in-app cookie setup so desktop origin fetch works without launch-time env vars.

## Solution

- Keep `bag_dir` for `tunebag.sqlite`, `tls/`, `covers/`, and a music path index.
- Store audio under configurable `music_dir` (default `bag_dir/music`) with layout:
  - Album: `artist/year - release name/NN - track name.ext`
  - Mix: `artist/year - title/title.ext`
  - Missing year omits the year segment; real extensions via magic sniff (never `.bin`).
- Migrate legacy `blobs/` on startup and relocate on `setMusicDir`.
- Peers “This device”: music folder picker + cookies (file all platforms; browser pulldown desktop).
- Rust host only; Python bag audio layout may diverge.

## Tickets

- `01` readable layout + path index
- `02` legacy migrate + `setMusicDir` + catalog path refresh
- `03` cookie override verbs
- `04` Peers UI + prefs + start wiring
- Docs: ADR-0013 + CONTEXT

## Out of Scope

- Remote peer aliases, Python parity, Bandcamp cookies, Intent chrome.
