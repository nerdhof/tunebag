# 01: Release Cache owns File acquisition

**What to build:** Making a local File (peer copy or origin fetch, then stage → remux → commit) is owned by Release Cache as one `ensure_complete` path. Cache fill still decides which Releases to fetch and whether origin is allowed, and still announces Cache presence; it no longer owns staging, remux, or the Mix/Album copy loops. Seekable commit rules stay as today ([ADR-0018](../../../docs/adr/0018-seekable-file-at-cache-fill.md)). CONTEXT Release Cache / Cache fill bullets match the code after this ticket.

**Blocked by:** None (can start immediately)

**Status:** resolved

- [x] Release Cache exposes `ensure_complete` (peer then optional origin) with injected peer-bytes and origin adapters
- [x] Stage → remux → commit (and failure cleanup) live only on that path; Mix and Album share it
- [x] Cache fill passes `should_continue` / origin-allow gates and keeps `announce_presence`; it does not own File-making helpers
- [x] Unit tests lock ensure with fake peer/origin adapters (incl. cancel); seekable/remux integration stays green
- [x] CONTEXT Release Cache / Cache fill wording matches ownership (glossary already intended this; fix any drift)

## Comments

- Architecture deepen C1. Work order: first on the Cache track; unblocks 02.
- Prefactor pointers (staleness OK): `ensure_complete_worker` / `copy_*` / `fetch_origin_*` on Cache fill; `commit_mix` / `commit_album` on Release Cache; remux module + ADR-0018.
- Presence Events stay Cache fill / Journal (ADR-0015), not Release Cache.

## Answer

`ReleaseCache::ensure_complete` (`crates/tunebag-core/src/release_cache/ensure.rs`) is the one path that makes a File, with `PeerSource` / `OriginSource` ports and a `FillGate` for Cache fill's gates and loading chrome. `commit_mix`, `commit_album`, staging and the incomplete-Album cleanup are private to Release Cache.

- `43f65ae` refactor(release-cache): own File acquisition in ensure_complete
- `c3b513c` merge of `integrate/architectural-consistency` (ticket 05)

Intentional small differences from the four old loops:

- A dropped (unassigned) origin Album now removes its staging directory at once.
- Refreshed origin cookies from a Mix are shared even if the Release was just unassigned (Album already did).
- Peer error text gets the same whitespace / ANSI / length cleanup as origin errors.
- The artist label is read before the transfer, not after.

Known failing test, also failing before this ticket at `c864ac2`: `annotate_notices` (`mixRate` also marks `player`).
