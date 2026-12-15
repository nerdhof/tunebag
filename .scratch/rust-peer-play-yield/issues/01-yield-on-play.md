# 01: Peer play yield on Play + serve yield

**What to build:** On Rust Device core, when local Play arms transport, best-effort ask live trusted Peers to yield (pause if playing); handle inbound yield the same way. Never block or fail local Play on peer errors.

**Blocked by:** —

**Status:** ready-for-agent

- [x] Local Play (Python-parity trigger points) schedules `_request_peers_yield` equivalent against live trusted Peers
- [x] Inbound Peer yield pauses when locally playing; idle is a no-op (no playhead rewrite)
- [x] HTTP / meet path matches Python wire (`/api/player/yield` or current parity); failures logged, local play continues
- [x] README “Not ported” Peer play yield row removed; tests cover pause / idle / fail-open

## Acceptance

Two paired Devices (Rust↔Rust or Rust↔Python): start Play on A while B is playing → B pauses, A keeps playing. Kill or blackhole B → A Play still succeeds. Idle B unchanged by yield.
