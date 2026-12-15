# 01: seed Explore on empty Event log

**What to build:** On Rust Device core first boot with an empty Event log, create the Explore Intent with Python-parity metadata and this device’s default hours.

**Blocked by:** —

**Status:** ready-for-human

- [x] Empty-log start appends Explore (`EXPLORE_INTENT_ID`, untagged-only tags, Explore distribution/seed, default device hours)
- [x] Non-empty log is a no-op (idempotent)
- [x] Wired from Rust host start / fresh bag path (not only tests)
- [x] README “Not ported” Explore seed row removed; fresh_bag / tests updated

## Acceptance

Fresh Rust data dir → Shell start → Intents lists Explore with this Device’s hours; second start does not duplicate. Existing bags unchanged. Catalog Releases still arrive via artist ingest or Peer Sync.
