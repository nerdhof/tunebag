# 04: Verb routing table — Locked | ReleasedIo

**What to build:** One verb table: name → typed args parser + execution mode (`Locked` | `ReleasedIo` with prepare → IO outside SESSION → optional commit). Rows cover SyncCatalog, PeerRpc, Takeover, PeerDiscovery/headline (from [shell-startup-latency 02](../../shell-startup-latency/issues/02-session-release-discovery-headline.md)), and OriginListing (from **03**). ffi asks the table for mode and runs one runner; `with_takeover` / in-process paths share rows. Fold thin `takeover.rs` phases into Takeover rows rather than deleting the ADR-0019 ordering. `invoke_matrix` may iterate the table.

**Blocked by:** 03

**Status:** resolved

- [x] Verb table with `Locked` | `ReleasedIo` modes and rows for SyncCatalog, PeerRpc, Takeover, PeerDiscovery/headline, OriginListing
- [x] `ffi.rs` stops maintaining a separate method-name classify list for releasing verbs; one runner
- [x] Takeover Peer-I/O ordering (ADR-0019: no Journal across Peer fetch) encoded in the Takeover row
- [x] `invoke_matrix` (or equivalent) can iterate modes/rows without duplicating names
- [x] Existing releasing verbs remain green (sync, peer RPC, takeover, discovery/headline, Artist listing)

## Comments

- Architecture deepen C4. **Also requires** [shell-startup-latency 02](../../shell-startup-latency/issues/02-session-release-discovery-headline.md) **resolved** before claim (PeerDiscovery/headline row must exist in code). Tracker `Blocked by: 03` only; treat startup 02 as an external gate in Comments / claim checklist.
- Prefactor pointers: `ffi.rs` (`invoke_*_releasing_session`); `invoke.rs` (`is_peer_rpc_method`, `is_takeover_method`, `peer_rpc_prepare`, `takeover_plan` / `takeover_commit`); `takeover.rs`; `playback.rs` `with_takeover`.
- Do not start on the critical path of `integrate/shell-startup-latency`; land after that integrate (or merge) has 02 done.

## Answer

`crates/tunebag-core/src/verbs.rs` holds the verb table: one row per verb (name, args parser, `Locked` | `ReleasedIo`) and one runner over a `SessionLock`, used by both the FFI `SESSION` and in-process `CoreSession::invoke`. A `ReleasedIo` row's `prepare` (held) returns the I/O closure (released), which returns a reply or a commit (held). `ffi.rs` only looks up the row; the classify list, the four `invoke_*_releasing_session` helpers, the `invoke.rs` predicates / prepare / commit helpers and `with_takeover` are gone. `invoke::dispatch` asks the table first.

- `22c7cbe` refactor(core): route releasing verbs through one verb table
- `integrate/deepen-play-session` at `5f71fa8` was already contained; no merge commit.

Rows:

| Family | Verbs | Mode |
|---|---|---|
| SyncCatalog | `syncCatalog` | `ReleasedIo` |
| PeerRpc | `peerPlayhead` / `peerPause` / `peerPlay` / `peerMarkPlayed` / `peerSkip` | `ReleasedIo` |
| Takeover | `beginTransport` / `playIntent` / `resumeListening` | `ReleasedIo` |
| OriginListing | `artistsSearch` / `artistsListUploads` | `ReleasedIo` |
| PeerDiscovery / headline | `refreshDiscovery` / `cacheSupplyHeadline` | `Locked` |

- **Discovery / headline are `Locked` on purpose.** Startup-latency 02 left no SESSION-held Peer I/O: both accept at once and meet on core-owned threads. `ReleasedIo` would put the meet back on the host invoke thread.
- **Takeover (ADR-0019):** the order (locked refusals and source → unlocked fetch / yield → locked arm) is in the Takeover rows. `takeover.rs` keeps the types, `takeover_source` and `fetch`. The Peer listener's Play runs the `resumeListening` row's `plan` / `commit` under its own locks, with its shorter timeout.
- Args are now parsed once per call; takeover args used to be parsed in three places.

**Not covered:** pairing verbs still hold SESSION across Peer HTTP, and the Shell's single host invoke thread still queues behind a slow `ReleasedIo` verb (out of scope in the spec). Not device-smoked. Clippy is not installed on this toolchain, so it was not run.

Tests: `cargo test -p tunebag-core` 563 passed, 2 failed, both also failing before this change: `annotate_notices::annotate_verbs_notify_exactly_the_sections_their_events_touch` and `catalog_maintenance::tests::rejected_release_fills_up_before_the_verb_returns` (intermittent).
