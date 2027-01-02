# tunebag-core (Rust)

Headless Device core behind the C ABI in `include/tunebag_core.h` (`tunebag_core_*`).

## Scope: the green slice (ADR-0014)

- `cdylib` + C ABI (`include/tunebag_core.h`)
- Session lifecycle: `bridge_start` / `stop` / `ping`; a fresh `data_dir` bootstraps identity + empty bag in Rust (ticket 01)
- The Shell listen + pack loop: pair, Sync, Peer Cache fill, Playlog / Player / play signals, annotate (Rate, Tag,
  Reject, Un-reject, Drop), section notices. Every other `bridge_invoke` name is in the [Invoke matrix](#invoke-matrix)
  as `NotImplemented` (loud, never an empty success).
- Rust tests: `tests/fresh_bag.rs`, `tests/invoke_matrix.rs`, `tests/ffi_abi.rs`, `tests/peer_wire_two_bag.rs` (Rust↔Rust HTTPS wire)
- Desktop/mobile Shells: **Rust only** (ADR-0014); `TUNEBAG_CORE_BACKEND=python` fails at start (Python Device sunset)

## Start ABI and capabilities

`tunebag_core_bridge_start(name, data_dir, origin_fetch)`:

- Empty or missing `data_dir`: creates the bag Python would (`tunebag.sqlite`, WAL): Device id (UUID v4),
  Ed25519 Event-signing keypair (PKCS#8 v1 PEM), self-signed P-256 Device TLS cert + key
  (CN `tunebag:<name>`, 10 years), an empty Event log, then seeds the default **Explore** Intent when
  the log is empty (Python `seed_default_intents_if_empty`). Sync remains the multi-device Catalog path;
  Releases still arrive via artist ingest or Peer Sync.
- Existing bag: reuses its identity (device id is stable; `name` is only used when minting).
- `origin_fetch` is the Shell/SKU flag (restricted = `false`). It is **not** read from the environment
  and **not** stored in the bag; every start supplies it. Native plugins read it from Info.plist /
  manifest meta-data `dev.tunebag.origin_fetch` (macOS also falls back to `TUNEBAG_ORIGIN_FETCH`, default true).
- A second `start` without `stop` replaces the process session (Python's `bridge_start` is idempotent).
- Success means **cold-ready** (bag, CatalogJournal, Peer listener, legacy `blobs/` migrated). The native host
  then invokes `warmBoot`, which returns at once: Cache presence reconcile and origin cookies publish run on
  core threads. A full-SKU Android host prepares yt-dlp (off its host lane) before that call.
- A bag that has Events but no `catalog_snapshot` (or a stale/unreadable one) replays the Event log on start, verifying every signature, then rewrites the snapshot (Catalog + per-author `author_seq` watermarks).

| Capability | Source |
|---|---|
| `capabilities.origin_fetch` | start argument. When true, Cache fill may download from origin after peer miss (native HTTP + yt-dlp CLI); when false (restricted SKU), origin is never attempted. |

## Event log (ticket 03)

Rust owns the Event log on the shared bag (`events`, `catalog_snapshot`, `meta` snapshot keys) with the same
rules as Python `CatalogJournal` / `projection.py`, so a Python Peer and a Rust Shell merge one Catalog.

- `CoreSession::append_local(type, payload)`: next per-author `seq`, Ed25519 signature over Python's
  `_event_bytes` (sorted keys, `ensure_ascii`, `datetime.isoformat()`, float `repr`), SQLite row
  (`payload_json` = full wire JSON), projection. An invalid payload persists nothing and burns no `seq`.
- `CoreSession::ingest_events(events)`: sorts by `(device_id, seq)`; accepts only the next contiguous
  per-author `seq` (duplicates when `seq <= wm`, ignore when `seq > wm + 1` — no lookahead cache);
  skips self-authored and unpaired-author Events; buffers not-yet-paired authors until `device_paired`
  (flush in seq order); verifies known authors (`InvalidSignature` fails the batch).
- `author_cursors()` / `events_after_cursors()`: the cursor body and export of an Event pull (wire: Peer meet below).
- Start: load disposable snapshot (Catalog + optional `author_seq`) and tail-replay rows after
  `snapshot_tip_rowid` only; missing `author_seq` hydrates once via SQL `GROUP BY` then rewrites.
  Else full replay. Snapshots are written after each append/ingest batch (not after `playhead`;
  tail replay covers it) and on drop.
- Every applied Event (local, foreign, or flushed from the unknown-author buffer) marks the section notices of
  Python `_VIEW_SECTIONS_FOR_EVENT` (`playhead`: none); `invoke_json` delivers them.
- Appending invokes: pairing (`device_paired` / `device_unpaired`, ticket 04) and `syncCatalog` (ingest, ticket 05);
  the annotate verbs (ticket 08, next section) call the `CoreSession` methods above.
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
- **Host** (`pairSessionStart`): Peer HTTPS is already up from Device start; this opens the ephemeral PIN session and
  returns `{pin, offer: {v:2, url, session_id, pin}}`. Routes: `GET /api/pairing`, `GET /api/pair/session`,
  `POST /api/pair/session/{join,confirm,cancel}`, `GET /api/health`. PIN TTL 120 s, 5 attempts then the session is
  burned (same as Python). The PIN is only returned to the local `pairSessionStatus {includePin:true}`; the wire route
  never takes `include_pin` (Python's does, which lets any LAN client read the PIN).
- Listener: bound at `CoreSession::start` (not only during pairing) so Peers can meet after Shell restart. Config:
  `TUNEBAG_PEER_BIND` (default `0.0.0.0`), `TUNEBAG_PEER_HOST` (host in offer/Locator URL; default LAN address),
  `TUNEBAG_PEER_PORT` when set (including `0` = new OS port each start). When `TUNEBAG_PEER_PORT` is unset, reuse
  `meta.peer_listen_port` from the bag (written on each successful bind) so stored Locators stay valid across restarts;
  if that port is busy, fall back to OS-assigned and persist the new one (Peers may need a meet/re-pair once).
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
Emitters call `notice::mark(..)` and the thread that ran the work flushes (`invoke_json` / `start`, the Peer
connection, nudge, fill and pairing-expiry threads; table in `src/notice.rs`). Events map to sections in the Journal
(`sections_for_event`); non-Event changes (Cache bytes, pairing session) mark their section where they happen.
`notice::emit` is `mark` + `flush` for tests.

## Peer meet + Sync (ticket 05)

Event pull serves the durable `payload_json` rows as NDJSON (not parse→re-serialize). `serde_json`
can shift Python float literals by 1 ULP (e.g. playhead `2975.1059999999998` → `2975.106`), which
breaks Ed25519 verify on the Peer.

Peer meet is mTLS with a cert pin (ADR-0011), compatible with Python's Peer listener (`peer_mtls.py`) in both
directions. Code: `peer_sync.rs` (Sync client + listener routes), `peer_http.rs` (TLS).

- **Client** (`syncCatalog`): for every paired Peer that has a Locator (`locator_hints`, written at pairing), `POST
  {url}/api/events/pull` with `{"cursors": <per-author max seq>, "limit": 2000}`. Loops while the Peer sets
  `x-tunebag-truncated: true`, ingesting each batch before the next pull (playhead-heavy bags stay memory-bounded).
  TLS verifies the Peer presents **exactly the pinned Device cert** (from its `device_paired` Event; handshake
  signatures still checked) and presents this Device's cert. The authenticated pull is the meet gate (as Python
  `_ensure_http_peer_meet`); 404 falls back to `GET /api/events`. After the pass, Rust **nudges** each Peer
  (`POST {peer}/api/sync`) so they pull Rust-authored Events (Python auto-sync parity). Per-Peer results come back in
  `peers[]`; one dead Peer never blocks another, and a wrong cert ingests nothing.
- **Listener** (same server as pairing): `GET /api/events`, `POST /api/events/pull`, `POST /api/sync`, and
  `POST /api/player/yield` are served only when the client cert's SHA-256 matches a paired Peer's pin (`401`
  otherwise, like Python's `require_trusted_peer_cert`). Pairing routes stay open (TOFU). `POST /api/sync` (Peer nudge)
  starts our own pull in the background, then kicks Cache fill (Python `peer_sync` parity: remote Played / Sequence may
  update this Device's Assignment), and returns at once; nudges coalesce. Outbound nudge after Played / Skip / Reject
  waits until fillup `SEQUENCE_BUILT` is durable (`defer_nudge`), so Peers never pull Played alone with a stale Sequence
  head. `POST /api/player/yield` pauses local playback when playing (idle is a no-op); `{ok, yielded, playing}`.
  File / cover / fill routes: next section.
- **Discovery**: Locator path only. A Rust guest starts its listener before joining so the host stores its URL.
  LAN discovery: native DNS-SD (macOS `NetService`, Android `NsdManager`) advertises/browses
  `_tunebag._tcp.local.`; core `refreshDiscovery {ads}` fetches `GET /api/pairing`, refreshes
  trusted Locator hints, and fills `peersSnapshot.candidates` for unknown ads. Paste locator
  remains the escape hatch. That pass runs on a core thread: every invoke shares one host thread, so
  the verb returns the current snapshot (`discovering: true`) and the `peers` notice reports the result.
  A trusted Peer that passes meet is pulled and then gets the same Sync finish as `syncCatalog`.
- Guarded by `tests/test_tunebag_core_sync.py` (Rust Shell as `shell_driver` <-> live Python Peer listener, and a
  Python agent / mTLS httpx client against the Rust listener).

## Peer Cache fill + origin + playable path (ticket 06 + rust-origin-fetch)

Code: `cache_fill.rs` (fill pass, snapshots, playable path, `POST /api/fill`), `fill_plan.rs` (pure fill
policy: urgency, actionable gating, origin decision), `origin_download/`
(native HTTP + yt-dlp CLI), `peer_bytes.rs` (Python `HttpPeerBytes` over the pinned mTLS client),
`peer_file_serve.rs` (File / cover routes served to Peers),
`release_cache.rs` (on-disk Cache layout; `ensure_complete` in `release_cache/ensure.rs`), `peer_http.rs` (HEAD, streamed GET, file responses).

- **Fill** (`requestFill`; also kicked by `syncCatalog`, peer nudge after pull, and mDNS `follow_discovered` after
  meet): one background pass at a time (a request mid-pass coalesces into one more pass). Candidates are the missing,
  non-Rejected Releases of this Device's Assignments, soonest needed first. Each File is made by
  `ReleaseCache::ensure_complete` (stage → remux → commit). **Peer first**: copy from the first live
  Peer that holds the Release **completely** (`HEAD` / `GET` into `music_dir/.partial`). **Then origin** when policy
  allows (`origin_fetch` true, not waiting on a preferred live Peer, Metered allowlist / Fill now/all):
  `origin_download::fetch_audio_bytes` (hearthis/Bandcamp native HTTP; YouTube/SoundCloud via `yt-dlp` CLI —
  resolve `TUNEBAG_YTDLP` → adjacent binary → `PATH` → Homebrew / `~/.local/bin` (Finder-safe); cookies `TUNEBAG_COOKIES` / `TUNEBAG_COOKIES_FROM_BROWSER`).
  Concurrent caps: `PEER_COPIES=2`, `ORIGIN_DOWNLOADS_PER_PLATFORM=2`. A Release is dropped if unassigned mid-fetch.
  Peer/origin transfer errors record `failed` + `cache_error`; preferred-Peer wait / gated origin stay `pending`.
- **Seekable File** (`media_remux.rs`): before commit, peer and origin audio with more than one `sidx` box (fragmented
  MP4) is remuxed to progressive MP4: desktop via `ffmpeg` (`TUNEBAG_FFMPEG`, else `PATH`), Android via the
  `MediaMuxer` adapter `RustHostBridge` registers. No remuxer or a failed remux refuses the commit (`failed` +
  `cache_error`, retried on a later pass). Progressive audio needs no remuxer.
- **Live Peers** (`peer_online.rs`, sole owner): paired Peers with a Locator that pass the meet. Warm boot probes them once; meets run on core threads only. Snapshots never
  touch the network; `cacheSupplyHeadline` answers from the last probe and, when live vs waiting matters, starts a
  new one in the background (`cache` notice if the live set changed). After a successful local fill, if this Device is preferred
  origin, peers assigned that mix get `POST /api/fill`.
- **Layout** (Rust host): audio under configurable `music_dir` (default `data_dir/music`) as
  `artist/year - title/title.ext` (Mix) or `artist/year - release/NN - track.ext` (Album), with sniffed
  extensions; bag keeps sqlite/tls/covers + `music_index.json`. Legacy `blobs/<uuid>` migrates on start.
  Python escape-hatch bags may still use opaque `blobs/` (audio paths not interchangeable).
  Covers stay at `covers/<mix_id>`; **Cover hydrate** (`cover_hydrate.rs`) gets them from a live Peer, then origin,
  at the end of a fill pass and on demand (`coverPath` / `artistCoverPath` / artist ingest).
- **Snapshots**: `cacheSnapshot` / `cacheSupplyHeadline` are Python's `cache_groups` shapes: a group is an Intent with
  an Assignment on this Device (Sequence order, then Assignment order), plus an `Other` group for local Files with no
  Assignment; mix `status` is `cached` / `loading` (with byte progress) / `failed` / `pending`.
- **`playablePath`** (`intentId`, `mixId`, optional `timelineSeconds`): local path the Shell decodes. Mix: the blob
  and `startSeconds = timeline`. Album: the track file at that Album-timeline position, `startSeconds` inside it,
  `timelineBaseSeconds` = file start on the Album timeline. A miss is `{ready:false, reason}` with Python's reasons and
  never kicks a fill. Timeline defaults to the stored playhead.
- **Listener** (pinned client cert, `401` otherwise): `HEAD|GET /api/files/{id}` (complete only; Albums 404 on GET),
  `GET /api/files/{id}/tracks/{n}`, `HEAD|GET /api/covers/{id}`, `POST /api/fill` (fill nudge).
- Guarded by `crates/tunebag-core/tests/peer_wire_two_bag.rs` (peer fill and pass-end cover pull between two bags over
  mTLS) and in-crate `fill_plan::tests` / `cache_fill::policy_tests` / `peer_file_serve::tests` / `origin_download`
  unit tests.
- **Soft -> Hard Reject deletes** also run at the start of every fill pass (so after Sync and every fill kick), and
  from `requestFill` and `syncCatalog` before they return (Python polls a schedule the same way, no timer).
- **Unassigned File prune** (Cache "Other" group) runs at the **end** of every fill pass (Python `fill_caches`), so
  assignment ingest, startup `requestFill`, and mid-pass Assignment loss all drop orphan Files. Play signals still
  prune immediately.
- **File retention** (`src/file_retention.rs`, pure) names what both deletes take: Soft -> Hard due ids, unassigned
  prune candidates given a keep set (the Release being decoded, the previous-File cushion); Soft -> Hard takes no
  keep set, those bytes are due regardless. Retire-delete eligibility has no caller: every retired Release is
  sticky Played / Skipped and keeps its bytes. With no verb in flight (fill pass through the hook the session
  installs, so Cache fill holds no listen state; Sync finish; `requestFill`) the choice is made under Journal +
  Playback and the delete runs with both released. Verbs delete under their own Journal.
- Not ported: intent folders (`intents/<id>/` links), display-title cleanup in snapshots, listen-progress urgency of
  the fill order, Artist listing ingest.

## Listen: Playlog, Player and play signals (ticket 07)

`src/playback.rs` (local Player state + transport verbs), `src/settle_plan.rs` (pure Advance settle plan), `src/soft_skip.rs` (pure Soft Skip target), `src/playlog.rs` (`playlog` / `playerState` DTOs),
`src/sequence.rs` (fillup). Shell decodes; Rust arms transport and writes the Events.

- **Decode state is local, not an Event** (mesh Current / Listening mode are Events: `beginTransport` / `playIntent` / `resumeListening` publish Current + `playing`, `pause` / `stop` publish `paused` / `stopped`; a Peer yield pauses locally and writes neither): live current Release, Intent in play, last reported position, Album
  track index and the Playlog previous-File cushion (5 min, same as Soft Reject).
- **Events**: `PLAYHEAD` per position report (no notice), `LAST_HEARD` + `PLAYED` at natural end / Player Mark
  played, `SKIPPED` immediately on Skip; `PLAYED` / `SKIPPED` carry the optional source `intent_id` (Playlog past rows
  show `past_kind` + `source_intent_id`); `PAST_CLEARED` (Previous-restore) un-Plays / un-Skips: Played / Skipped / the
  clear are last-by-author-time per Release, so apply order never matters. Playlog offset 0 is the mesh Current Release.
- **Maintenance** (Python `after_catalog_change`): Played and Skipped run Sequence **fillup** for every
  Intent (drop Played / Skipped / Rejected, keep queued order, top up to the largest Device budget with a
  CPython-compatible seeded draw, `ASSIGNMENT_SET` per Device in the hours), prune unassigned Files (never the Release
  playing, the retained previous, or a Soft Rejected or sticky Played / Skipped one — those keep their bytes), and
  kick a Cache fill. Stop also prunes. `src/sequence.rs` takes an explicit starting Sequence so Drop
  (ticket 08) reuses it.
- **Notices**: begin / pause / stop / Mark played / Skip / natural end mark `player` + `playlog`; `seek` marks `player`;
  Events add their usual sections (`mixes`, `intents`, `cache`, `playlog`).
- Outbound auto-sync nudges run after Sync, pairing trust, and non-`PLAYHEAD` local Events (annotate / listen
  boundaries). On `beginTransport` / `playIntent` / `resumeListening`, best-effort Peer play yield (`POST /api/player/yield`, fire-and-forget; never
  blocks or fails local Play). Not ported:
  display-title cleanup (raw titles), catalog order (Python iterates insertion order, Rust uses id order, which only changes which equal-weight Release a draw picks).
- **Takeover Playhead** (ADR-0019, `src/takeover.rs`, Takeover rows of the verb table): when `beginTransport` / `playIntent` / `resumeListening` (also via
  Peer `POST /api/player/play`) arms the mesh Current another Device is listening to (mode not `stopped`, not decoding
  here), core first asks that Peer's `/api/player/playhead` with no Journal lock held, yields it synchronously if audible,
  arms from that position and appends `PLAYHEAD`. Unreachable / other Release = Event-log Playhead. Refusals run before
  the yield. The position is the Peer's in-memory Playhead (`tickPlayhead` from Shell decode; durable `reportPlayhead`
  stays throttled).
- Guarded by `tests/playlog_listen.rs`, `tests/play_intent.rs`, `tests/resume_listening.rs`, `tests/peer_yield.rs`, `tests/listen_notices.rs` (Device core API seam) and
  `tests/test_tunebag_core_listen.py` (Rust Shell <-> live Python Peer).

## Annotate: Rate, Tag, Reject, Un-reject, Drop (ticket 08)

`src/annotate.rs` (`mixRate`, `mixTag` / `mixUntag`, `mixReject`, `mixUnreject`, `intentSequenceDrop`) and Player `rejectAndContinue` in `src/playback.rs`. Replies match
Python `DeviceCoreApi` (`{ok, mix:{..}}`; Drop: `{ok, intent_id, mix_id, entries, files, fill_in_progress}`).

- **Events**: `MIX_RATED`, `MIX_TAG_ADDED` / `MIX_TAG_REMOVED` (never the legacy full-set `MIX_TAGGED`), `MIX_REJECTED`,
  `MIX_UNREJECTED`. Guards mirror Python: a blank / already present Tag, an absent Untag, a repeated Reject and an
  Un-reject of a non-Rejected Release append nothing. Unknown Mix and stars outside 1..5 are refused before any write.
- **Maintenance** (Python `after_catalog_change`): Reject runs Sequence fillup for
  every Intent and kicks a Cache fill; Un-reject appends `MIX_UNREJECTED` only (Sequence-neutral; the Release may
  re-enter on a later under-budget fillup or Regenerate). Soft Rejected Files are kept (pruning skips them); Reject
  and Un-reject first delete the File and cover of Releases whose 5-minute Soft window ended. So do `syncCatalog`,
  `requestFill` and every fill pass (Python polls a schedule; Rust derives the due ones from the projected
  Reject author times, so a restart needs no re-arming and no timer thread exists).
- **Drop** (ADR-0010): trims the Release from that Intent's Sequence, fills up from the trimmed queue (excluding the
  trimmed Release from that fillup's draws), prunes, kicks a fill. Only `SEQUENCE_BUILT` / `ASSIGNMENT_SET` /
  `ASSIGNMENT_CLEARED` record it: no Drop Event / durable exclusion; a later fillup or Regenerate may still draw it.
  Refuses an unknown Intent, a Release not in the Sequence, and the live current Release of that Intent (Skip instead).
- **Notices**: the Event -> section map of the Journal. Rate / Tag / Un-reject: `mixes` + `playlog`; Reject: plus
  `intents` + `cache` (fillup Events); Drop: `intents` + `cache` + `playlog`.
- Test seams: `CoreSession::advance_clock_seconds` (doc-hidden) moves the Device clock to cross the Soft window.
- Guarded by `tests/annotate.rs`, `tests/annotate_notices.rs` (Device core API seam) and
  `tests/test_tunebag_core_annotate.py` (Rust Shell <-> live Python Peer: the curation reaches the Python Catalog).
- Outbound peer nudge after annotate Events (same path as Sync / pairing).

## Verb table (session use)

`src/verbs.rs` has one row (name, args parser, mode) per verb that releases the session across Peer or Origin I/O, plus
the two discovery verbs. One runner serves the FFI host (`SESSION` mutex) and in-process `CoreSession::invoke`; a verb
without a row is `Locked`. ffi keeps no method-name list, so a new releasing verb is one row. Pairing verbs have no row:
their Peer HTTP still holds the session.

| Mode | Steps | Rows |
|---|---|---|
| `ReleasedIo` | `prepare` (session held) → I/O (released) → optional commit (held) | `syncCatalog`; `peerPlayhead` / `peerPause` / `peerPlay` / `peerMarkPlayed` / `peerSkip`; takeover `beginTransport` / `playIntent` / `resumeListening`; `artistsSearch` / `artistsListUploads` |
| `Locked` | handler (held) | `refreshDiscovery`, `cacheSupplyHeadline`: they return at once and meet Peers on core-owned threads |

Guarded by `verbs::tests` (modes, runner) and `tests/invoke_matrix.rs` (every row is documented and answers).

## Desktop / mobile backend selection

Shells host **Rust only** ([ADR-0014](../../docs/adr/0014-rust-device-core-shell-host.md)). Policy lives in
`DeviceCoreBackendSelection.swift` / `device_core_backend.cc` (checked by packaging contract tests):

| `TUNEBAG_CORE_BACKEND` | Result |
|---|---|
| unset / `rust` / other | Rust (`libtunebag_core`). Unlinked core fails `start` loudly when `require_rust_core` is stamped |
| `python` | **Rejected** at start (“Python Device core removed”) |

`scripts/package_dmg_macos.sh` (and Linux/Windows package scripts) build the release core, export `TUNEBAG_CORE_LIB`,
copy it into the app bundle, and stamp `require_rust_core`. Wire proof: `tests/peer_wire_two_bag.rs`,
`tests/mesh_two_bag.rs`.

## Invoke matrix

Python `bridge_invoke` is the reference (53 names). `NotImplemented` fails loudly: `bridge_invoke_json`
returns NULL and `tunebag_core_last_error()` reads `not implemented: <method> is not implemented in
tunebag-core yet (<owner>)`. Never an empty success. Tickets are `.scratch/rust-core-green-slice/issues/NN-*.md`. Guarded by
`tests/invoke_matrix.rs` (every row is invoked).

Rust-only methods (implemented, not Python names, so not rows): `fillStatus` returns `{fill_in_progress, downloads:[{mix_id, title, downloaded_bytes, total_bytes}]}` without the `cacheSnapshot` groups or size walk (the Shell's Peer-online notification reads it on `cache` notices); `warmBoot` is host-only (never the Shell), returns `{ok}` without waiting for its work and is safe to repeat (see Start ABI); `discoveryAdvertisement` returns this Device's NSD fields (`serviceType` `_tunebag._tcp.local.`, `name`, `fingerprint`, `short_code`, `locator`, `pairing`); `rememberPeerLocator` writes `locator_hints` for a paired Peer (`deviceId`, `url`) and does not change trust; `resumeListening` resumes the mesh Current when Listening mode is `paused` (local File required; mode `playing`, peer yield, never picks another Release), returns `{mixId, intentId, playing, positionSeconds}` for Shell decode and refuses otherwise — the Peer listener `POST /api/player/play` runs the same verb; `yieldPlayback` returns `{ok, yielded, playing}` (Peer takeover pause if playing; idle no-op) for tests and in-process callers — the product wire is Peer listener `POST /api/player/yield`; `peerPlayhead` / `peerPause` / `peerPlay` / `peerMarkPlayed` / `peerSkip` (`deviceId`) are short-timeout (~1.5s) mTLS RPCs to that Peer's `/api/player/playhead|pause|play|mark_played|skip`. Any other name outside this table fails with `unknown bridge method: <name>`.

| Method | Rust status | Notes / owner |
|---|---|---|
| `capabilities` | implemented | `origin_fetch` from the start argument |
| `isMetered` | implemented | `{metered, supported:true}` session Metered flag (`supported` is Rust-only; parity tests strip it) |
| `setMetered` | implemented | `{ok, metered}`; needs `metered` bool — gates origin under Metered (current+next allowlist; Fill now/all override) |
| `musicDirSettings` | implemented | `{musicDir}` absolute path of the audio root (default `dataDir/music`) |
| `setMusicDir` | implemented | `{ok, musicDir}`; needs `path` — relocates indexed Files to the new root |
| `originCookiesSettings` | implemented | `{cookiefile?, cookiesFromBrowser?, override}` effective cookies (session override beats env) |
| `setOriginCookies` | implemented | `{ok, cookiefile?, cookiesFromBrowser?}`; set one of `cookiefile` / `cookiesFromBrowser`, or neither to clear override |
| `intents` | implemented | `id` + `name` from the projected Catalog (Events); fresh bag seeds Explore |
| `peersSnapshot` | implemented | paired Peers from applied `device_paired` Events plus live LAN `candidates` |
| `refreshDiscovery` | implemented | with `ads` (native browse): returns the snapshot at once (`discovering`); background pairing fetch, trusted hint refresh + meet/sync, unknown → `candidates`, `peers` notice; without `ads`: snapshot only |
| `playerState` | implemented | Player chrome (Python `player_state` keys + `listening_mode`, `listening_device_id` / `listening_device_name` from the winning `listening_mode_set` author, `focused_intent_id`): the playing Intent's live current or play target, with Playhead position (age-gated resume when idle/stopped), optional `bookmark_seconds` (stale Playhead >10 min), `soft_skip_target_seconds` (where the first Skip seeks, `null` for hard Skip; ADR-0020), Album track index, stars / tags / played / rejected; optional `intentId` |
| `cacheSnapshot` | implemented | per-Intent groups with Cache status per Mix; `fill_in_progress` is live (single-flight Peer fill) |
| `cacheSupplyHeadline` | implemented | Python kinds (`filling`, `empty`, `ready`, `peer_fill` / `origin`, `waiting_for_peer`, `origin_unavailable`); `origin` kinds when `origin_fetch` is true; never meets inline (last probe, refreshed in the background) |
| `eventsPage` | implemented | newest-first catalog Event page for Activity (`limit` default 64, optional `beforeRowid`, default exclude `playhead`); `{entries, has_more, next_before_rowid}` |
| `unpair` | implemented | appends `device_unpaired` (+ drops the Locator hint); returns `peersSnapshot` |
| `renameDevice` | implemented | self-rename display name; appends `device_renamed` (ids/keys untouched); returns `{ok, name, localDevice}` |
| `pairSessionStart` | implemented | host: opens the ephemeral session, binds the Peer listener on first use, returns the PIN + offer |
| `pairSessionStatus` | implemented | `includePin` is honoured for this local verb only (never over the wire) |
| `pairSessionJoin` | implemented | guest: `pin` + `peerUrl` (+ `sessionId`); refuses with the host's reason (`invalid PIN`, ...) |
| `pairSessionConfirm` | implemented | host or guest SAS confirm; `waiting` until the other human confirms |
| `pairSessionRefresh` | implemented | guest: completes once the host finished (writes `device_paired`) |
| `pairSessionCancel` | implemented | burns the session; a guest also tells the host |
| `syncCatalog` | implemented | mTLS Event pull from every paired Peer with a Locator, then kicks a Cache fill pass; returns `{ok, peers:[{id, name, ok, applied.. \| error}]}` (an unreachable / unpinned Peer is reported, not fatal) |
| `requestFill` | implemented | single-flight background Cache fill: peer-first then origin when allowed (`{ok, scheduled}`); optional `overrideIntentId` / `overrideAllIntents` |
| `playablePath` | implemented | `{ready, path, startSeconds, timelineBaseSeconds}` or `{ready:false, reason}` (Python reasons); needs `intentId`, `mixId` |
| `coverPath` | implemented | `{path}` of the local cover or `null`; needs `mixId` |
| `artistCoverPath` | implemented | `{path}` of the local artist image or `null`; needs `artistId` |
| `playlog` | implemented | Playlog DTO (`items` offset -N..+N: 0 = the mesh Current Release in any Listening mode, including `stopped` (else this Device's armed transport while the Catalog has none); upcoming from +1 = the mesh Focused Intent's full Sequence minus Current, never clipped by Assignment, capped at 99; `anchor_mix_id`, `listening_mode`, `listening_device_id` / `listening_device_name`, `current_is_focused_head` (mesh Current is the Focused Sequence head: paused ▶ resumes), `upcoming_truncated` + `upcoming_remaining`, Cache + Reject chrome per row); `intentId` only applies until an Intent is Focused |
| `focusIntent` | implemented | Focus intent: appends `focused_intent_set` only (no Current / mode / yield); `intentId` required, refuses unknown; re-Focus is a no-op; deletes adhoc Intents that are not the new Focus |
| `beginTransport` | implemented | `{mixId, intentId, playing, positionSeconds}`: arm Shell-hosted decode (local File required); also publishes mesh Current + mode `playing`; needs `intentId`, optional `mixId`, optional `positionSeconds` (explicit start: wins over takeover, committed as `PLAYHEAD` unless near-zero over a stale bookmark), optional `holdPlayhead` (mode not `stopped`: resume the stored Playhead at any age) |
| `playIntent` | implemented | **Play intent** / Playlog row ▶ (ADR-0017): `{mixId, intentId, playing, positionSeconds}` (+ `message` when nothing is local). Optional `intentId` (default: Catalog Focused Intent; when given it becomes Focus), optional `mixId` (row ▶: moved to Sequence[0], needs a local File). Pulls the first local File to Sequence front; nothing local = Current Sequence[0], mode `stopped`. Appends Current + mode `playing`, peer yield (fail-open); refuses without Focus / on an empty Sequence |
| `previousRestore` | implemented | **Previous-restore** (ADR-0017) on a Playlog past row: `{mixId, intentId, playing, positionSeconds}`. `mixId` required. Appends `past_cleared` (un-Played + un-Skipped; skipped when the row is only the ◀ cushion), places the Release at Sequence[0] of the **Focused Intent** when its filter matches (else source Intent, else any Intent that takes it) with fillup, parks the displaced mesh Current at Sequence[1] of the Intent that lists it (no-op if already there / alone / not listed), `focused_intent_set` when that Intent is not already Focused, Current + mode `playing` (restarts at 0:00), peer yield (fail-open). Clears the ◀ cushion so the parked Current stays Playlog +1. Refuses an unknown / Rejected / non-past Release or one without a local File, before any Event. Past playlog rows also expose `matches_intent_filter` + `switch_intent_id` for Shell ⇄ Focus |
| `tickPlayhead` | implemented | `{positionSeconds}`; updates in-memory Playhead only (Peer playhead / yield); no Event, no notice; needs `positionSeconds` |
| `reportPlayhead` | implemented | `{positionSeconds}` (the projected Playhead); writes `PLAYHEAD`, no notice; needs `positionSeconds` |
| `reportReleaseEnd` | implemented | `{outcome: track_advance / release_continue / idle, mixId, positionSeconds}`; Album mid-timeline → `track_advance`; Release end: Last heard + Played + the **same settle** as `skip` / Mark played (`mixId` = new Current or `null`) — not a Skipped retire |
| `skip` | implemented | Advance (ADR-0017): retires the mesh Current as an immediate sticky `SKIPPED` (`intent_id` = **source Intent** for the past row: playing-from → optional `intentId` hint → Focus → listing Intent; no Last heard, no delay), fills up every Sequence, then settles Current from the **Focused Intent** (optional `intentId` is Focus fallback only when nothing is Focused): first complete local File (pulled to front, mode `playing`, peer yield), else Sequence[0] `stopped` (+ `message`), else none (`mixId: null`, `stopped`). Never wraps. Reply `{mixId, retiredMixId, playing, message?}`; refuses without a Current |
| `pause` | implemented | `{ok}`; commits the Playhead, keeps current + Intent for resume; mesh mode `paused` |
| `seek` | implemented | `{positionSeconds}` (clamped, projected); needs `positionSeconds` |
| `stop` | implemented | `{ok}`; rewinds the current Release to 0:00, mesh mode `stopped`; keeps Current + mesh Focus, never marks Played |
| `markPlayed` | implemented | no `mixId` / the mesh Current = Last heard + Played (`intent_id` = source Intent, same precedence as `skip`) + the **same settle** as `skip` (reply as `skip`); another `mixId` only marks it Played (`{mixId}`) — no Last heard, no `intent_id`, no settle (Playlog past has no timestamp until a later Last heard) |
| `mixRate` | implemented | annotate: `MIX_RATED {mix_id, stars}`; stars 1..5, unknown Mix refused |
| `mixReject` | implemented | annotate: `MIX_REJECTED` (no-op if already Rejected), fillup + Cache re-kick; Soft -> Hard File delete (5 min, also from Sync / fill / `playlog`); does not advance Current |
| `rejectAndContinue` | implemented | Player Reject of the mesh Current: `MIX_REJECTED` (idempotent) + **Rejected** fillup (not Played/Skipped retire-delete) + the same settle as `skip` (reply as `skip`); no sticky Skipped / Played / Last heard; Soft Reject keeps File bytes. Refuses without a Current. Optional `intentId` is the Focus fallback when nothing is Focused |
| `mixUnreject` | implemented | annotate: `MIX_UNREJECTED` (no-op if not Rejected); Sequence-neutral (no rebuild/fillup) |
| `mixTag` | implemented | annotate: `MIX_TAG_ADDED {mix_id, tag}` (trimmed, lower-cased; blank or present = no Event) |
| `mixUntag` | implemented | annotate: `MIX_TAG_REMOVED` (absent = no Event) |
| `intentSequenceDrop` | implemented | annotate Drop (ADR-0010): trim + fillup for one Intent, no Drop Event; refuses the live current Release |
| `intentsSnapshot` | implemented | Intents tab: intent rows + additive `coverage` / `devices` |
| `intentCreate` | implemented | Intents edit: create + rebuild Sequence / Assignments (optional `adhoc`) |
| `artistAdhocIntent` | implemented | Catalog artist cover: replace any adhoc with a temporary Intent for `artistId` (local 8h budget, `adhoc: true`); `{ok, intentId, hasLocal}`; Shell then Focuses or Play-intents |
| `intentUpdate` | implemented | Intents edit: metadata / full `deviceHours` replace; keep matching Sequence order + fillup |
| `intentDelete` | implemented | Intents edit: delete Intent + prune |
| `intentSetHours` | implemented | Intents edit: per-device budget (+ optional `expiresAt`); Sequence fillup (not redraw) |
| `intentRefreshSequence` | implemented | Intents edit: new seed + rebuild |
| `intentSequence` | implemented | Intents tab: Shared sequence entries + assignments |
| `intentSequenceQueue` | implemented | Catalog Queue (ADR-0012): front/back place + fillup; refuses Rejected + live current |
| `mixesSnapshot` | implemented | Catalog tab: all Releases (`mix_row` fields; raw title) |
| `mixMatchingIntents` | implemented | Catalog Queue: Intents matching a Release (id + name) |
| `tagsSuggest` | implemented | Catalog tag suggestions (`query` prefix; empty = all by popularity) |
| `artistsSnapshot` | implemented | Catalog artist chrome (`artists` counts) |
| `artistsAdd` | implemented | Catalog artist URL ingest (background worker; `{ started: true }`) |
| `artistsSearch` | implemented | Discover: platform artist name search (`query`, optional `platforms` / `limit`; sync `{ hits }`, each with `inCatalog`); refused without `origin_fetch` |
| `artistsListUploads` | implemented | Discover expand: read-only `list_uploads` preview (`url`, optional `limit`; sync `{ uploads, inCatalog }`; no Catalog write); refused without `origin_fetch` |
| `artistsRefresh` | implemented | Re-list known artists; optional `artistIds` (same async shape) |
| `artistDelete` | implemented | Catalog sticky artist delete (`artistId`; Sequence fillup + File cleanup) |
| `activitySnapshot` | implemented | operational Activity notes ring (`{entries: [{ts, level, message}]}`) |

## Not ported yet

| Area | Python anchor |
|------|----------------|
| Operational Activity INFO chatter | Python `note()` start/end lines; Rust v1 notes WARNING failures only (`activitySnapshot` + Shell merge) |
| Auto-sync nudge after local Events | `agent` (ticket 08 notes) |

Periodic / network-change browse (`tick_discovery` with offline exponential backoff / path change) lives in the Shell Device-core plugins (macOS `NWPathMonitor` + Android `ConnectivityManager`), not in this crate.

## Build

```bash
./scripts/build_tunebag_core.sh          # debug dylib path on stdout
RELEASE=1 ./scripts/build_tunebag_core.sh

# Android arm64-v8a (NDK) — stages into TunebagDeviceCore jniLibs (shell-dogfood 07)
./scripts/build_tunebag_core_android.sh
RELEASE=1 ./scripts/build_tunebag_core_android.sh

# iOS device + simulator staticlibs → TunebagCore.xcframework (ticket 14 / 12 extension)
./scripts/build_tunebag_core_ios.sh
RELEASE=1 ./scripts/bundle_tunebag_core_ios.sh
```

Android builds use **bundled sqlite** (no system `libsqlite3` on NDK) and compile JNI entry points for Kotlin `RustHostBridge` into the same `libtunebag_core.so`.

Linux release/CI packaging and Windows (`build_tunebag_core.sh` on MSYS/MINGW/CYGWIN, or any host with `BUNDLED_SQLITE=1`) also pass **`bundled-sqlite`** so the dylib does not depend on a distro `libsqlite3`. macOS host builds leave the default (system SQLite).

## iOS (ticket 14)

`bundle_tunebag_core_ios.sh` builds **`TunebagCore.xcframework`** (aarch64 device + aarch64 simulator staticlibs, bundled sqlite) under `dist/tunebag-core-ios/` and stages a copy into `apps/shell/macos/TunebagDeviceCore/ios/Frameworks/` for the iOS plugin podspec. The Shell links the same C ABI as macOS (`tunebag_core_*` via `RustHostBridge.swift`).

## Seekable migrator (throwaway)

Converts a legacy Cache once: remuxes non-seekable Files through the fill gate (`media_remux.rs`, host `ffmpeg`)
and deletes `*.tunebag-seekable` sidecars. Shell no longer remuxes on play ([ADR-0018](../../docs/adr/0018-seekable-file-at-cache-fill.md)),
so run it on every dogfood Cache **before** merging that removal to `main` or releasing. Delete the tool afterwards
(follow-up chore, not done):
`src/seekable_migrate.rs` (+ its `lib.rs` lines), `examples/migrate_seekable.rs`, `tests/seekable_migrate.rs`,
`scripts/migrate_seekable_android.sh`, this section.

**Mac** — quit Shell first. `music_dir` is Peers → Music folder (also `~/.tunebag/<Device>/music_root`; unset means
`~/.tunebag/<Device>/music`). Legacy `blobs/` move into it when Shell starts, so start Shell once before.

```text
cargo run -p tunebag-core --example migrate_seekable -- <music_dir>
```

**Every** fragmented MP4 under `music_dir` is rewritten in place, Tunebag's or not. If it is a shared folder such as
`~/Music`, keep a clone first: `cp -Rc ~/Music /tmp/Music.bak`.

**Android** — USB debugging, `ffmpeg` and `cargo` on the Mac. The script force-stops Shell; keep it closed until done.

```text
scripts/migrate_seekable_android.sh            # ANDROID_SERIAL=... with more than one device
```

The default is the shared media folder (`/sdcard/Android/media/dev.tunebag.shell/music`); pass another device path as
the argument. adb cannot reach a Cache in app-private storage: move it to shared media in Peers first. Every File is
pulled to the Mac to be checked, so expect the whole Cache to cross the cable.

Failures are listed, leave the File untouched, and exit non-zero; re-running is safe. A Shell built before
ADR-0018 writes a File's sidecar again when it plays it (harmless).
