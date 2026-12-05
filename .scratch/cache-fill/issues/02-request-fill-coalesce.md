# 02: Move request_fill coalesce onto Cache fill

**What to build:** Cache fill owns background fill single-flight: `request_fill`, coalesce of follow-up Fill now / Fill all overrides, `wait_for_fill`, and `fill_in_progress`. DeviceAgent `request_fill` (and any wait/in-progress helpers callers use) become thin delegates. Connect, play, unmetered, Catalog maintenance async kicks, UI/Peer HTTP fill, and CLI keep working through the agent without racing two download pools.

**Blocked by:** 01 — Extract Cache fill sync pass

**Status:** resolved

- [x] `request_fill` / coalesce / `wait_for_fill` / `fill_in_progress` live on Cache fill
- [x] DeviceAgent entrypoints are thin delegates; maintenance, UI listener, Peer listener, and CLI still reach fill
- [x] A kick while fill is in progress coalesces overrides and does not start a second pool
- [x] Async fill behavior covered by existing or moved coalesce tests stays green

## Comments

- Implemented: CacheFill owns `request_fill` / coalesce / `wait_for_fill` / `fill_in_progress` and once-per-pass peer cache; DeviceAgent delegates. New `tests/test_cache_fill_coalesce.py`; agent wiring suites green. Full suite still has pre-existing last_heard / unreject failures unrelated to this cut.
