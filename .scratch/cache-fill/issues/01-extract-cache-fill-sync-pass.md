# 01: Extract Cache fill sync pass

**What to build:** Cache fill owns the synchronous fill pass: urgency ordering, actionable gating (peer supply vs Metered / preferred-origin), per-Release ensure via Release Cache, session-local loading / `failed` status, Fill now / Fill all overrides on the sync path, peer fill nudges after a successful fetch, and end-of-pass prune + intent-folder refresh through ports. DeviceAgent constructs `CacheFillPorts` and keeps `fill_caches` (and Fill now / Fill all) as thin delegates. Live Peer handles and origin fetch construction stay injected; Metered flag stays on the Device. Behavior matches today’s sync fill.

**Blocked by:** None (can start immediately).

**Status:** resolved

- [x] Cache fill module exists with a `CacheFillPorts` bundle and owns the sync `fill_caches` pass
- [x] Urgency, actionable gating, Metered allowlist, preferred-origin wait, ensure-via-Release-Cache, and peer nudge live on Cache fill — not as DeviceAgent policy helpers
- [x] Session loading / `failed` state lives on Cache fill; DeviceAgent reads it only for remaining chrome
- [x] End of pass invokes prune + intent-folder refresh (+ view marks) through ports
- [x] DeviceAgent `fill_caches` / Fill now / Fill all are thin delegates; Catalog maintenance and HTTP keep calling the agent
- [x] Existing sync-path fill behavior stays green (Metered, peer vs origin, failures, ordering)

## Comments

- Implemented: `src/tunebag/cache_fill.py` (`CacheFill` + `BoundCacheFillPorts`); DeviceAgent constructs ports and delegates sync `fill_caches` / `fill_now` / `fill_all`. Coalesce / `request_fill` still on agent (issue 02). Focused fill suites green; full suite has pre-existing last_heard failures unrelated to this cut.

## Comments
