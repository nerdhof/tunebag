# 05: Peer and per-platform origin concurrency

**What to build:** Cap concurrent peer copies and origin downloads like Python.

**Blocked by:** 02

**Status:** resolved

- [x] `PEER_COPIES = 2` semaphore
- [x] `ORIGIN_DOWNLOADS_PER_PLATFORM = 2` per platform
- [x] Fill pass schedules concurrent work without breaking single-flight coalescing
