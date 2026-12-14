# 03: Holders-first fill + ingest kick

**Status:** ready-for-agent

**Blocked by:** 01, 02

## Acceptance

- [x] Live announced holders tried first by `(priority, device_id)`; then other live Peers
- [x] Supply check uses live announced holders before probing all
- [x] Foreign `release_cached` for assigned missing Release → `request_fill`
