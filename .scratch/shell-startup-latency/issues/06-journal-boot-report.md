# 06: CatalogJournal BootReport

**What to build:** Surface a **BootReport** from CatalogJournal boot: snapshot hit vs silent full Event-log replay (event count / path). Log or metric only — no Shell chrome. Presence reconcile under `hold()` is owned by ticket `04`; this ticket does not re-do that. Keep snapshot disposable per ADR-0001/0008.

**Blocked by:** 04

**Status:** resolved

- [x] Journal boot yields BootReport (snapshot | fullReplay + useful counters)
- [x] Silent snapshot-miss full replay is observable in logs/metrics
- [x] Unit test covers snapshot vs full-replay report shapes
- [x] No Shell UI / Device core API chrome for the report

## Comments

- Prefactor pointers: `crates/tunebag-core/src/journal.rs` (`boot`, `try_boot_from_snapshot`), `projection.rs` (`load_snapshot`).
- Spec: `.scratch/shell-startup-latency/spec.md`.
- May run in parallel with `05` after `04` resolves.

## Answer

_Draft: ticket stays `claimed` until the merger resolves it._

`Journal::boot` returns a crate-private `BootReport`; `Journal::open` logs it as one line per boot.

| Line after `tunebag-core journal boot: ` | Meaning |
|---|---|
| `snapshot tail_events=N` | Snapshot loaded, N log rows replayed on top |
| `full_replay events=N miss=no_snapshot` | No snapshot row or its meta |
| `full_replay events=N miss=projection_version stored=A current=B` | Snapshot from another `PROJECTION_VERSION` |
| `full_replay events=N miss=snapshot_failed` | Read, decode or tail replay failed; snapshot cleared |

- **Where:** Android logcat, tag `TunebagStartup`, INFO, not gated by the trace property. Elsewhere stderr. An app's stderr does not reach logcat, so Android calls `__android_log_write` (`liblog`, no new crate).
- **"Event count / path"** is read as the row count and which boot path ran, not a filesystem path.
- `events` counts log rows read, including ones replay skips (unpaired author, unverifiable playhead).
- The underlying error of `snapshot_failed` is not logged: it can quote snapshot values.
- A fresh bag reports `snapshot tail_events=0`, because bootstrap seeds an empty snapshot.
- If the full replay itself fails, `open` returns that error and no boot line is written.
- Snapshot use and disposal are unchanged (ADR-0001/0008). No Shell or Device core API change.

### Verification

- `journal.rs` unit tests cover both shapes, all three miss reasons and the line text.
- `scripts/build_tunebag_core_android.sh` (debug) builds; the `.so` needs `liblog.so`. The line was not observed on a device.
- `cargo test -p tunebag-core --no-fail-fast`: `annotate_notices` and `rejected_release_fills_up_before_the_verb_returns` fail, and both fail the same way without this change (6 of 6 runs). `cancel_honors_stdout_progress_lines` failed in one run and passed in later ones.
