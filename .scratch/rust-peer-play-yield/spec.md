Status: ready-for-agent

# Rust Peer play yield

## Problem Statement

On Play, Python best-effort asks reachable trusted Peers to pause local playback (`_request_peers_yield` / `POST /api/player/yield`) so only one Device is audible. Failures never block local play; unreachable Peers are left alone. Playing state is not an Event. Rust Device core still omits this — two Devices can keep sounding after one starts transport.

## Solution

Port Peer play yield into `tunebag-core`: on local Play (and any other Python paths that request yield), ask live trusted Peers to yield; serve/handle yield so this Device pauses when a Peer asks. Match Python semantics (fire-and-forget HTTP for remote Peers, no-op when idle, never fail local play).

## User Stories

1. As a listener who starts Play on Device A, I want Device B to pause if it was playing so only one speaker is active.
2. As a Device that is idle, I want yield to be a no-op so idle Peers do not rewrite playheads.
3. As a listener, I want a blackholed Peer never to stall or fail local Play.

## Implementation Decisions

- Tracker: this directory; ticket `01`.
- Wire: Peer listener `POST /api/player/yield` (or current Python parity); in-process peers if any stay on the same call path Python uses.
- Trigger: same moments Python calls `_request_peers_yield` (Play / arm transport) — do not invent new product moments.
- Single-flight + coalesce for HTTP yields if Python already does (avoid stampeding Peers).

## Testing Decisions

- Unit: yield pauses when playing; no-op when idle; local Play succeeds when peer yield fails.
- Integration / mock Peer: Play on A → B receives yield and pauses.
- README “Not ported” Peer play yield row removed; matrix/docs updated if applicable.

## Out of Scope

- Replicated playing state / Event-log “now playing”
- Cross-network relay for yield
- Changing Pause / Stop / Skip product semantics
