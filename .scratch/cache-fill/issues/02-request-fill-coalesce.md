# 02: Move request_fill coalesce onto Cache fill

**What to build:** Cache fill owns background fill single-flight: `request_fill`, coalesce of follow-up Fill now / Fill all overrides, `wait_for_fill`, and `fill_in_progress`. DeviceAgent `request_fill` (and any wait/in-progress helpers callers use) become thin delegates. Connect, play, unmetered, Catalog maintenance async kicks, UI/Peer HTTP fill, and CLI keep working through the agent without racing two download pools.

**Blocked by:** 01 — Extract Cache fill sync pass

**Status:** ready-for-agent

- [ ] `request_fill` / coalesce / `wait_for_fill` / `fill_in_progress` live on Cache fill
- [ ] DeviceAgent entrypoints are thin delegates; maintenance, UI listener, Peer listener, and CLI still reach fill
- [ ] A kick while fill is in progress coalesces overrides and does not start a second pool
- [ ] Async fill behavior covered by existing or moved coalesce tests stays green

## Comments
