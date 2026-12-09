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
- `author_cursors()` / `events_after_cursors()`: the cursor body and export of an Event pull (wire: Peer meet below).
- Start: snapshot + tail replay (rows after `snapshot_tip_rowid`), else full replay. Snapshots are written in
  Python's blob shape after each append/ingest batch (not after `playhead`, which is frequent; tail replay
  covers it) and on drop.
- Every applied Event (local, foreign, or flushed from the unknown-author buffer) marks the section notices of
  Python `_VIEW_SECTIONS_FOR_EVENT` (`playhead`: none); `invoke_json` delivers them.
- Appending invokes: pairing (`device_paired` / `device_unpaired`, ticket 04) and `syncCatalog` (ingest, ticket 05);
  the annotate verbs (ticket 08) call the `CoreSession` methods above.
- Python interop is guarded by `tests/test_tunebag_core_events.py` (Python-signed fixture, a real Python
  Device's Events, Rust-signed Events replayed and ingested by Python, snapshot equality).
  Fixture: `tests/tunebag_core_event_fixtures.py` -> `tests/fixtures/python_signed_events.json`.

## Pairing (ticket 04)

Ephemeral PIN / QR pairing with SAS confirm, wire-compatible with Python `DeviceAgent` (`agent.py`
`*_pairing_session` / `receive_pair_*`, `web.create_peer_app` pairing routes, `pairing.py` transcripts), so a Rust
Shell and a Python Device pair in **either direction** and write the same `device_paired` Event (id, name,
`public_key_pem`, priority, Device TLS cert + pin). Code: `pairing.rs` (Crockford fingerprint / PIN / SAS, join + confirm
transcripts, TLS pin), `pair_session.rs` (session state machine, trust append, listener routes), `peer_http.rs`
(blocking HTTP/1.1 client + TLS server).

- **Guest** (`pairSessionJoin` with `pin` + `peerUrl` [+ `sessionId`]): fetches `GET /api/pairing`, signs the join
  transcript (Ed25519, includes both Device TLS pins), `POST /api/pair/session/join`, then `Confirm` signs the confirm
  transcript. Waits (`waiting: true`) until the host human confirmed; `pairSessionRefresh` (or a second Confirm)
  completes once the host session is `complete`, then appends `device_paired` and remembers the Locator
  (`locator_hints`, same row Python writes). SAS is computed locally and compared with the host's.
- **Host** (`pairSessionStart`): binds the Peer HTTPS listener on first use (Device TLS cert, no client auth yet) and
  returns `{pin, offer: {v:2, url, session_id, pin}}`. Routes: `GET /api/pairing`, `GET /api/pair/session`,
  `POST /api/pair/session/{join,confirm,cancel}`, `GET /api/health`. PIN TTL 120 s, 5 attempts then the session is
  burned (same as Python). The PIN is only returned to the local `pairSessionStatus {includePin:true}`; the wire route
  never takes `include_pin` (Python's does, which lets any LAN client read the PIN).
- Listener config (host-level, env): `TUNEBAG_PEER_BIND` (default `0.0.0.0`), `TUNEBAG_PEER_PORT` (default `0` =
  OS-assigned), `TUNEBAG_PEER_HOST` (host in the offer URL; default the LAN address, else `127.0.0.1`).
- A Rust **guest** starts its Peer listener before it joins so its payload carries its `url`; the Python host stores
  that Locator and can meet it back (Sync).
- Client TLS is **TOFU** (no cert verification) and only for the pairing window, exactly like Python's
  `tofu_httpx_client`; Peer meet uses the pinned cert (next section).
- Guarded by `tests/test_tunebag_core_pairing.py` (live Python Peer, both directions and both Confirm orders; the Rust
  Shell runs as `examples/shell_driver.rs` over the C ABI) and transcript vectors from Python in `pairing.rs` tests.

## Section notices

`tunebag_core_bridge_subscribe_notices(cb, ctx)` / `tunebag_core_bridge_unsubscribe_notices()` mirror
the Python embed: payload is `{"section":"<id>"}` (ids only; ids match `UIViewSection`). Single
subscriber (a second subscribe replaces the first); subscribe fails with `device core bridge not
started` before `start`; `stop` unsubscribes; unsubscribe is idempotent and, once it returns, no
callback is running or will fire (the host may free `ctx`). Callbacks run on the mutating thread
after the session lock is released, coalesced per flush in Python's fixed section order.
Emitters call `notice::mark(..)`; `invoke_json` flushes. Only the test hook `notice::emit` exists
until mutating invokes land (tickets 03+); each ticket adds its Event → section mapping.

## Peer meet + Sync (ticket 05)

Peer meet is mTLS with a cert pin (ADR-0011), compatible with Python's Peer listener (`peer_mtls.py`) in both
directions. Code: `peer_sync.rs` (Sync client + listener routes), `peer_http.rs` (TLS).

- **Client** (`syncCatalog`): for every paired Peer that has a Locator (`locator_hints`, written at pairing), `POST
  {url}/api/events/pull` with `{"cursors": <per-author max seq>}`. TLS verifies the Peer presents **exactly the pinned
  Device cert** (from its `device_paired` Event; handshake signatures still checked) and presents this Device's cert.
  The authenticated pull is the meet gate (as Python `_ensure_http_peer_meet`); 404 falls back to `GET /api/events`.
  NDJSON Events are ingested through the Journal (dedupe, verify against the author's pinned key, project) and the
  Catalog snapshot follows, so `intents` / `cacheSnapshot` fill from peer-authored data. Per-Peer results come back in
  `peers[]`; one dead Peer never blocks another, and a wrong cert ingests nothing.
- **Listener** (same server as pairing): `GET /api/events`, `POST /api/events/pull`, `POST /api/sync` are served only
  when the client cert's SHA-256 matches a paired Peer's pin (`401` otherwise, like Python's
  `require_trusted_peer_cert`). Pairing routes stay open (TOFU). `POST /api/sync` (Peer nudge) starts our own pull in
  the background and returns at once; nudges coalesce. Not served yet: `/api/player/yield` -> `404` (File / cover / fill routes: next section).
- **Discovery**: Locator path only. A Rust guest starts its listener before joining so the host stores its URL.
  mDNS advertise / browse is **not** ported (`peersSnapshot.candidates` stays empty); the two-bag proof uses pairing
  Locators or explicit URLs.
- Guarded by `tests/test_tunebag_core_sync.py` (Rust Shell as `shell_driver` <-> live Python Peer listener, and a
  Python agent / mTLS httpx client against the Rust listener).

## Peer Cache fill + playable path (ticket 06)

Code: `cache_fill.rs` (fill pass, snapshots, playable path, listener routes), `peer_bytes.rs` (Python
`HttpPeerBytes` over the pinned mTLS client), `release_cache.rs` (on-disk Cache layout), `peer_http.rs` (HEAD,
streamed GET, file responses).

- **Fill** (`requestFill`; also kicked by `syncCatalog`): one background pass at a time (a request mid-pass coalesces
  into one more pass). Candidates are the missing, non-Rejected Releases of this Device's Assignments, soonest needed
  first. Each is copied from the first live Peer that holds it **completely**: `HEAD /api/files/{id}` (Album track
  count in `x-tunebag-tracks`), then `GET` of the Mix blob or every Album track, streamed into a `.partial` staging
  path and renamed into `blobs/` only when whole (Album: all-or-nothing directory). A Release is dropped, not stored,
  if it stopped being assigned meanwhile. A Peer that cannot supply a Release leaves it `pending`; a failed copy
  records `failed` + `cache_error` until the next success.
- **Live Peers**: paired Peers with a Locator that pass the meet (the authenticated Event pull, whose Events are
  ingested) at the start of a pass. Snapshots never touch the network; `cacheSupplyHeadline` uses the last pass.
- **Origin is not implemented.** `origin_fetch` (start flag) only shapes the headline copy (`origin` vs
  `peer_fill`, `origin_unavailable`). A gap no Peer can supply stays `pending`; Rust never attempts a download and
  never reports it as failed.
- **Layout** (same as Python, bags are interchangeable): Mix `blobs/<mix_id>`, Album `blobs/<mix_id>/NN-<title>-<track
  id>.bin`, covers `covers/<mix_id>`. Covers for the Assignment (and the first Sequence entries) are pulled from Peers.
- **Snapshots**: `cacheSnapshot` / `cacheSupplyHeadline` are Python's `cache_groups` shapes: a group is an Intent with
  an Assignment on this Device (Sequence order, then Assignment order), plus an `Other` group for local Files with no
  Assignment; mix `status` is `cached` / `loading` (with byte progress) / `failed` / `pending`.
- **`playablePath`** (`intentId`, `mixId`, optional `timelineSeconds`): local path the Shell decodes. Mix: the blob
  and `startSeconds = timeline`. Album: the track file at that Album-timeline position, `startSeconds` inside it,
  `timelineBaseSeconds` = file start on the Album timeline. A miss is `{ready:false, reason}` with Python's reasons and
  never kicks a fill. Timeline defaults to the stored playhead.
- **Listener** (pinned client cert, `401` otherwise): `HEAD|GET /api/files/{id}` (complete only; Albums 404 on GET),
  `GET /api/files/{id}/tracks/{n}`, `HEAD|GET /api/covers/{id}`, `POST /api/fill` (fill nudge).
- Guarded by `tests/test_tunebag_core_cache_fill.py` (Rust Shell as `shell_driver` <-> live Python Peer; Python's real
  `HttpPeerBytes` against the Rust listener).
- Not ported: Metered / preferred-origin gating (`setMetered` is out of the slice), pruning unassigned Files, intent
  folders (`intents/<id>/` links), display-title cleanup in snapshots, listen-progress urgency (play signals, ticket 07).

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
| `peersSnapshot` | implemented | paired Peers from applied `device_paired` Events (`candidates` stay empty: no mDNS) |
| `refreshDiscovery` | alias | same as `peersSnapshot`; no mDNS browse (Locator hints from pairing are the discovery path) |
| `playerState` | implemented | approximate: always the idle default shape until Playlog (ticket 07) |
| `cacheSnapshot` | implemented | zero-bucket groups per Intent; `fill_in_progress` is `false` |
| `cacheSupplyHeadline` | implemented | only `filling` / `empty` / `ready` kinds |
| `unpair` | implemented | appends `device_unpaired` (+ drops the Locator hint); returns `peersSnapshot` |
| `pairSessionStart` | implemented | host: opens the ephemeral session, binds the Peer listener on first use, returns the PIN + offer |
| `pairSessionStatus` | implemented | `includePin` is honoured for this local verb only (never over the wire) |
| `pairSessionJoin` | implemented | guest: `pin` + `peerUrl` (+ `sessionId`); refuses with the host's reason (`invalid PIN`, ...) |
| `pairSessionConfirm` | implemented | host or guest SAS confirm; `waiting` until the other human confirms |
| `pairSessionRefresh` | implemented | guest: completes once the host finished (writes `device_paired`) |
| `pairSessionCancel` | implemented | burns the session; a guest also tells the host |
| `syncCatalog` | implemented | mTLS Event pull from every paired Peer with a Locator, then kicks a Cache fill pass; returns `{ok, peers:[{id, name, ok, applied.. \| error}]}` (an unreachable / unpinned Peer is reported, not fatal) |
| `requestFill` | implemented | single-flight background Cache fill from live Peers (`{ok, scheduled}`); origin is never attempted |
| `playablePath` | implemented | `{ready, path, startSeconds, timelineBaseSeconds}` or `{ready:false, reason}` (Python reasons); needs `intentId`, `mixId` |
| `coverPath` | implemented | `{path}` of the local cover or `null`; needs `mixId` |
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
| Origin download | `origin_download` (native HTTP + `ytdlp_backend` fallback); Peer Cache fill is ported (ticket 06) |
| mDNS advertise / browse | `discovery` |
| Section notices on the C ABI | `device_shell_host.bridge_subscribe_notices` (ticket 02) |

## Build

```bash
./scripts/build_tunebag_core.sh          # debug dylib path on stdout
RELEASE=1 ./scripts/build_tunebag_core.sh
```

## iOS (ticket 14 — blocked)

`build_tunebag_core.sh` emits macOS `.dylib` and Linux `.so` only. iOS Shell needs `TunebagCore.xcframework` (static + FFI) — see `scripts/bundle_tunebag_core_ios.sh`. Until then, `TunebagDeviceCore` iOS uses `StubHostBridge.swift` and `start` returns `START_FAILED`.