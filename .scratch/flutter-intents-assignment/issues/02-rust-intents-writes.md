# 02: Rust Intent writes + expiry sweep

**What to build:** Port Intent create/update/delete/setHours/refreshSequence and enforce hours expiry on Rust.

**Blocked by:** 01

**Status:** resolved

- [x] Encode/append `INTENT_UPSERTED` / `INTENT_DELETED`; rebuild via existing sequence drafts; prune + request_fill
- [x] `intentCreate` / `intentUpdate` / `intentDelete` / `intentSetHours` / `intentRefreshSequence` wired
- [x] `apply_expired_hours` ported and called on sync/maintenance paths
- [x] README matrix + invoke tests

## Answer

Ported create/update/delete/setHours/refreshSequence + encode/rebuild/prune + `apply_expired_hours` on syncCatalog; tests in `tests/intents_assignment.rs`.
