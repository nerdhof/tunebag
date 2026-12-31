# 06: CatalogJournal BootReport

**What to build:** Surface a **BootReport** from CatalogJournal boot: snapshot hit vs silent full Event-log replay (event count / path). Log or metric only — no Shell chrome. Presence reconcile under `hold()` is owned by ticket `04`; this ticket does not re-do that. Keep snapshot disposable per ADR-0001/0008.

**Blocked by:** 04

**Status:** ready-for-agent

- [ ] Journal boot yields BootReport (snapshot | fullReplay + useful counters)
- [ ] Silent snapshot-miss full replay is observable in logs/metrics
- [ ] Unit test covers snapshot vs full-replay report shapes
- [ ] No Shell UI / Device core API chrome for the report

## Comments

- Prefactor pointers: `crates/tunebag-core/src/journal.rs` (`boot`, `try_boot_from_snapshot`), `projection.rs` (`load_snapshot`).
- Spec: `.scratch/shell-startup-latency/spec.md`.
- May run in parallel with `05` after `04` resolves.
