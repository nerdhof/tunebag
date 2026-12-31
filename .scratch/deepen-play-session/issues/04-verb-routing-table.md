# 04: Verb routing table — Locked | ReleasedIo

**What to build:** One verb table: name → typed args parser + execution mode (`Locked` | `ReleasedIo` with prepare → IO outside SESSION → optional commit). Rows cover SyncCatalog, PeerRpc, Takeover, PeerDiscovery/headline (from [shell-startup-latency 02](../../shell-startup-latency/issues/02-session-release-discovery-headline.md)), and OriginListing (from **03**). ffi asks the table for mode and runs one runner; `with_takeover` / in-process paths share rows. Fold thin `takeover.rs` phases into Takeover rows rather than deleting the ADR-0019 ordering. `invoke_matrix` may iterate the table.

**Blocked by:** 03

**Status:** ready-for-agent

- [ ] Verb table with `Locked` | `ReleasedIo` modes and rows for SyncCatalog, PeerRpc, Takeover, PeerDiscovery/headline, OriginListing
- [ ] `ffi.rs` stops maintaining a separate method-name classify list for releasing verbs; one runner
- [ ] Takeover Peer-I/O ordering (ADR-0019: no Journal across Peer fetch) encoded in the Takeover row
- [ ] `invoke_matrix` (or equivalent) can iterate modes/rows without duplicating names
- [ ] Existing releasing verbs remain green (sync, peer RPC, takeover, discovery/headline, Artist listing)

## Comments

- Architecture deepen C4. **Also requires** [shell-startup-latency 02](../../shell-startup-latency/issues/02-session-release-discovery-headline.md) **resolved** before claim (PeerDiscovery/headline row must exist in code). Tracker `Blocked by: 03` only; treat startup 02 as an external gate in Comments / claim checklist.
- Prefactor pointers: `ffi.rs` (`invoke_*_releasing_session`); `invoke.rs` (`is_peer_rpc_method`, `is_takeover_method`, `peer_rpc_prepare`, `takeover_plan` / `takeover_commit`); `takeover.rs`; `playback.rs` `with_takeover`.
- Do not start on the critical path of `integrate/shell-startup-latency`; land after that integrate (or merge) has 02 done.
