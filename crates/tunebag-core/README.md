# tunebag-core (Rust)

Headless Device core behind the same C ABI as macOS `PythonEmbed.h` (`tunebag_core_*`).

## AFK slice (ticket 12)

- `cdylib` + C ABI (`include/tunebag_core.h`)
- Session lifecycle: `bridge_start` / `stop` / `ping`; a fresh `data_dir` bootstraps identity + empty bag in Rust (ticket 01)
- Read-only `bridge_invoke` parity for Flutter-stable methods: `capabilities`, `isMetered`, `intents`, `peersSnapshot`, `cacheSnapshot`, `cacheSupplyHeadline`, `playerState` (catalog snapshot JSON from SQLite)
- Golden tests: `tests/test_tunebag_core_golden.py` + `crates/tunebag-core/tests/golden_parity.rs`
- macOS: `TUNEBAG_CORE_BACKEND=rust` + `TUNEBAG_CORE_LIB` (see `scripts/build_tunebag_core.sh`)

## Start ABI and capabilities

`tunebag_core_bridge_start(name, data_dir, origin_fetch)`:

- Empty or missing `data_dir`: creates the bag Python would (`tunebag.sqlite`, WAL): Device id (UUID v4),
  Ed25519 Event-signing keypair (PKCS#8 v1 PEM), self-signed P-256 Device TLS cert + key
  (CN `tunebag:<name>`, 10 years), an empty Event log, an empty Catalog snapshot. **No Explore / default
  Intent seed**; Intents and Releases arrive via Sync.
- Existing bag: reuses its identity (device id is stable; `name` is only used when minting).
- `origin_fetch` is the Shell/SKU flag (restricted = `false`). It is **not** read from the environment
  and **not** stored in the bag; every start supplies it. Native plugins read it from Info.plist /
  manifest meta-data `dev.tunebag.origin_fetch` (macOS also falls back to `TUNEBAG_ORIGIN_FETCH`, default true).
- A second `start` without `stop` replaces the process session (Python's `bridge_start` is idempotent).
- A bag that has Events but no `catalog_snapshot` (or a stale/unreadable one) replays the Event log on start, verifying every signature, then rewrites the snapshot.

| Capability | Source |
|---|---|
| `capabilities.origin_fetch` | start argument. Origin download itself is not implemented; the flag only keeps Cache chrome honest. |

## Event spine (ticket 03)

Rust owns the Event log on the shared bag (`events`, `catalog_snapshot`, `meta` snapshot keys) with the same
rules as Python `CatalogJournal` / `projection.py`, so a Python Peer and a Rust Shell merge one Catalog.

- `CoreSession::append_local(type, payload)`: next per-author `seq`, Ed25519 signature over Python's
  `_event_bytes` (sorted keys, `ensure_ascii`, `datetime.isoformat()`, float `repr`), SQLite row
  (`payload_json` = full wire JSON), projection. An invalid payload persists nothing and burns no `seq`.
- `CoreSession::ingest_events(events)`: skips seen ids, self-authored and unpaired-author Events; buffers
  Events from not-yet-paired authors until their `device_paired` is applied (author-time order); verifies
  everything else against the author's pinned key (`InvalidSignature` fails the batch).
- `author_cursors()` / `events_after_cursors()`: the cursor body and export of an Event pull (wire in ticket 05).
- Start: snapshot + tail replay (rows after `snapshot_tip_rowid`), else full replay. Snapshots are written in
  Python's blob shape after each append/ingest batch (not after `playhead`, which is frequent; tail replay
  covers it) and on drop.
- Every applied Event (local, foreign, or flushed from the unknown-author buffer) marks the section notices of
  Python `_VIEW_SECTIONS_FOR_EVENT` (`playhead`: none); `invoke_json` delivers them.
- No invoke appends or ingests yet (`syncCatalog` = ticket 05, annotate verbs = ticket 08); those call the
  `CoreSession` methods above.
- Python interop is guarded by `tests/test_tunebag_core_events.py` (Python-signed fixture, a real Python
  Device's Events, Rust-signed Events replayed and ingested by Python, snapshot equality).
  Fixture: `tests/tunebag_core_event_fixtures.py` -> `tests/fixtures/python_signed_events.json`.

## Section notices

`tunebag_core_bridge_subscribe_notices(cb, ctx)` / `tunebag_core_bridge_unsubscribe_notices()` mirror
the Python embed: payload is `{"section":"<id>"}` (ids only; ids match `UIViewSection`). Single
subscriber (a second subscribe replaces the first); subscribe fails with `device core bridge not
started` before `start`; `stop` unsubscribes; unsubscribe is idempotent and, once it returns, no
callback is running or will fire (the host may free `ctx`). Callbacks run on the mutating thread
after the session lock is released, coalesced per flush in Python's fixed section order.
Emitters call `notice::mark(..)`; `invoke_json` flushes. Only the test hook `notice::emit` exists
until mutating invokes land (tickets 03+); each ticket adds its Event → section mapping.

## Invoke matrix

Python `bridge_invoke` is the reference (52 names). `NotImplemented` fails loudly: `bridge_invoke_json`
returns NULL and `tunebag_core_last_error()` reads `not implemented: <method> is not implemented in
tunebag-core yet (<owner>)`. A name outside this table fails with `unknown bridge method: <name>`.
Never an empty success. Tickets are `.scratch/rust-core-green-slice/issues/NN-*.md`. Guarded by
`tests/invoke_matrix.rs` (every row is invoked) and `tests/test_tunebag_core_golden.py` (every Python name has a row).

| Method | Rust status | Notes / owner |
|---|---|---|
| `capabilities` | implemented | `origin_fetch` from the start argument |
| `isMetered` | implemented | always `false` (Python reads the metered flag) |
| `intents` | implemented | `id` + `name` from the projected Catalog (Events); empty on a fresh bag |
| `peersSnapshot` | implemented | paired Peers from applied `device_paired` Events (`candidates` empty until discovery, ticket 04/05) |
| `refreshDiscovery` | alias | same as `peersSnapshot`; no discovery refresh yet (ticket 04/05) |
| `playerState` | implemented | approximate: always the idle default shape until Playlog (ticket 07) |
| `cacheSnapshot` | implemented | zero-bucket groups per Intent; `fill_in_progress` is `false` |
| `cacheSupplyHeadline` | implemented | only `filling` / `empty` / `ready` kinds |
| `unpair` | NotImplemented | pairing + trust Events (ticket 04) |
| `pairSessionStart` | NotImplemented | pairing + trust Events (ticket 04) |
| `pairSessionStatus` | NotImplemented | pairing + trust Events (ticket 04) |
| `pairSessionJoin` | NotImplemented | pairing + trust Events (ticket 04) |
| `pairSessionConfirm` | NotImplemented | pairing + trust Events (ticket 04) |
| `pairSessionRefresh` | NotImplemented | pairing + trust Events (ticket 04) |
| `pairSessionCancel` | NotImplemented | pairing + trust Events (ticket 04) |
| `syncCatalog` | NotImplemented | peer meet + Event Sync (ticket 05) |
| `requestFill` | NotImplemented | peer Cache fill (ticket 06) |
| `playablePath` | NotImplemented | playable path (ticket 06) |
| `coverPath` | NotImplemented | cover path (ticket 06) |
| `playlog` | NotImplemented | Playlog (ticket 07) |
| `beginTransport` | NotImplemented | play signals (ticket 07) |
| `reportPlayhead` | NotImplemented | play signals (ticket 07) |
| `reportReleaseEnd` | NotImplemented | play signals (ticket 07) |
| `skip` | NotImplemented | play signals (ticket 07) |
| `pause` | NotImplemented | play signals (ticket 07) |
| `seek` | NotImplemented | play signals (ticket 07) |
| `stop` | NotImplemented | play signals (ticket 07) |
| `commitPendingSkips` | NotImplemented | play signals (ticket 07) |
| `markPlayed` | NotImplemented | play signals (ticket 07) |
| `mixRate` | NotImplemented | annotate (ticket 08) |
| `mixReject` | NotImplemented | annotate (ticket 08) |
| `mixUnreject` | NotImplemented | annotate (ticket 08) |
| `mixTag` | NotImplemented | annotate (ticket 08) |
| `mixUntag` | NotImplemented | annotate (ticket 08) |
| `intentSequenceDrop` | NotImplemented | annotate Drop (ticket 08) |
| `setMetered` | NotImplemented | out of green slice |
| `intentsSnapshot` | NotImplemented | out of green slice |
| `intentCreate` | NotImplemented | out of green slice |
| `intentUpdate` | NotImplemented | out of green slice |
| `intentDelete` | NotImplemented | out of green slice |
| `intentSetHours` | NotImplemented | out of green slice |
| `intentRefreshSequence` | NotImplemented | out of green slice |
| `intentSequence` | NotImplemented | out of green slice |
| `intentSequenceQueue` | NotImplemented | out of green slice |
| `mixesSnapshot` | NotImplemented | out of green slice |
| `mixMatchingIntents` | NotImplemented | out of green slice |
| `tagsSuggest` | NotImplemented | out of green slice |
| `artistsSnapshot` | NotImplemented | out of green slice |
| `artistsAdd` | NotImplemented | out of green slice |
| `artistsRefresh` | NotImplemented | out of green slice |
| `artistDelete` | NotImplemented | out of green slice |
| `activitySnapshot` | NotImplemented | out of green slice |

## Not ported yet

| Area | Python anchor |
|------|----------------|
| Explore / default Intent seed (deliberately skipped) | `agent.seed_default_intents_if_empty` |
| Event append / projection writes | `catalog_journal`, `projection` (ticket 03) |
| Playback transport + playhead | `playback`, `agent.begin_shell_transport` |
| Cache fill + origin | `cache_fill`, `origin_download` (native HTTP + `ytdlp_backend` fallback) |
| Pairing / SAS | `pairing` |
| Peer mTLS HTTPS + mDNS | `web.create_peer_app`, `discovery` |
| Section notices on the C ABI | `device_shell_host.bridge_subscribe_notices` (ticket 02) |

## Build

```bash
./scripts/build_tunebag_core.sh          # debug dylib path on stdout
RELEASE=1 ./scripts/build_tunebag_core.sh
```

## iOS (ticket 14 — blocked)

`build_tunebag_core.sh` emits macOS `.dylib` and Linux `.so` only. iOS Shell needs `TunebagCore.xcframework` (static + FFI) — see `scripts/bundle_tunebag_core_ios.sh`. Until then, `TunebagDeviceCore` iOS uses `StubHostBridge.swift` and `start` returns `START_FAILED`.