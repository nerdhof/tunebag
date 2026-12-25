# 01: Release Cache owns File acquisition

**What to build:** Making a local File (peer copy or origin fetch, then stage → remux → commit) is owned by Release Cache as one `ensure_complete` path. Cache fill still decides which Releases to fetch and whether origin is allowed, and still announces Cache presence; it no longer owns staging, remux, or the Mix/Album copy loops. Seekable commit rules stay as today ([ADR-0018](../../../docs/adr/0018-seekable-file-at-cache-fill.md)). CONTEXT Release Cache / Cache fill bullets match the code after this ticket.

**Blocked by:** None (can start immediately)

**Status:** ready-for-agent

- [ ] Release Cache exposes `ensure_complete` (peer then optional origin) with injected peer-bytes and origin adapters
- [ ] Stage → remux → commit (and failure cleanup) live only on that path; Mix and Album share it
- [ ] Cache fill passes `should_continue` / origin-allow gates and keeps `announce_presence`; it does not own File-making helpers
- [ ] Unit tests lock ensure with fake peer/origin adapters (incl. cancel); seekable/remux integration stays green
- [ ] CONTEXT Release Cache / Cache fill wording matches ownership (glossary already intended this; fix any drift)

## Comments

- Architecture deepen C1. Work order: first on the Cache track; unblocks 02.
- Prefactor pointers (staleness OK): `ensure_complete_worker` / `copy_*` / `fetch_origin_*` on Cache fill; `commit_mix` / `commit_album` on Release Cache; remux module + ADR-0018.
- Presence Events stay Cache fill / Journal (ADR-0015), not Release Cache.
