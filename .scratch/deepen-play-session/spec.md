Status: resolved (all tickets 01–05 + review-fix resolved)

# Deepen Play rule, File retention, SESSION listing, verb table, Soft Skip target

## Problem Statement

Architecture review (2026-12-31) + grilling found five residual shallow seams after [architectural-consistency](../architectural-consistency/spec.md):

1. **Playability** is re-derived across Listen check helpers, `prepare_transport`, and Cache fill `locate` / `playablePath`, with uneven Rejected refusal (Soft Rejected still armable on some paths).
2. **File retention** (Soft→Hard, prune keep set, retire-delete, presence announce helpers) is split across Playback and Cache fill, with a Cache↔Playback back-edge for Current / keep.
3. **Discover Artist search** holds the FFI SESSION lock across Origin HTTP; Shell re-normalizes Artist URLs and pulls `artistsSnapshot` only for Catalog membership.
4. **Verb routing** for SESSION-release modes is duplicated across `ffi.rs` classify arms and `invoke.rs` peer-rpc / takeover helpers; each new releasing verb touches many sites.
5. **Soft Skip target** math (Album timeline, bookmark floor) is mirrored in Dart while Device core already owns related timeline helpers; CONTEXT now says core chooses the target.

Startup-latency [02](../shell-startup-latency/issues/02-session-release-discovery-headline.md) owns Peer rediscovery / headline SESSION-release only — same *family*, not this scratch’s Artist listing ticket.

## Solution

Five tickets in one deepen order. CONTEXT already names **Play rule**, **File retention**, Soft Rejected not-armable, Soft Skip core-target / Shell-seek, and Discover `in_catalog`.

| ID | Outcome |
|----|---------|
| **01** | Pure **Play rule**; Rejected refused on all arm/play/locate/Queue paths; settle / play_target skip Rejected |
| **02** | Pure **File retention**; explicit keep set; no Cache↔Playback Current back-edge for prune |
| **03** | Origin Artist listing: SESSION snapshot→HTTP→`in_catalog`; Shell drops URL mirror + membership snapshot pull |
| **04** | Verb routing table (`Locked` \| `ReleasedIo`); collapses classify / releasing_session after 03 + startup-latency 02 |
| **05** | Soft Skip target on `playerState` (`soft_skip_target_seconds`); short ADR; Shell pass-through |

## User Stories

1. As a Device, I want one Play rule so Rejected Releases cannot be armed by any verb or `playablePath` while Soft still keeps File bytes for Un-reject.
2. As Cache fill / annotate, I want one File retention planner so Soft→Hard, prune, and retire share one keep rule without a Weak back to Playback.
3. As a listener on Discover, I want search not to block Play / Rate, and hits to show Catalog membership without Shell re-deriving Artist URL identity.
4. As a verb author, I want one SESSION-release row per verb so ffi stops reimplementing plan/fetch/commit choreography.
5. As Shell Soft Skip, I want core’s target seconds and only own arm window + decode seek.

## Implementation Decisions

- **01 Play rule:** `play_rule.rs`; kinds `BeginAssignment` (also `playablePath`), `BeginSequence`, `RowPlay`, `Restore`, `Resume`, `Queue`. ADR-0017 exemptions are inputs to `BeginAssignment`. Message strings stay at verbs. `settle_plan` / `play_target_for_intent` skip Rejected.
- **02 File retention:** pure planner; Playback passes keep set (`current` + previous-File cushion) each call; Journal holders still announce presence (ADR-0015).
- **03 Artist listing:** under SESSION snapshot normalized Artist URLs + `origin_fetch`; release SESSION; Source HTTP; join `in_catalog` on snapshot. No Journal commit. Not sync-finish (that is startup-latency 02). No new product noun.
- **04 Verb table:** modes `Locked` | `ReleasedIo` (prepare → IO outside SESSION → optional commit). Rows: SyncCatalog, PeerRpc, Takeover, PeerDiscovery/headline, OriginListing. One ffi runner; `invoke_matrix` may iterate. **Blocked by 03 and by shell-startup-latency 02 resolved.**
- **05 Soft Skip:** optional `soft_skip_target_seconds` on `playerState`; Shell deletes Dart target/timeline copies of the rule; arm window stays Shell. ADR at this ticket (core target / Shell seek; clarifies ADR-0013 “seek only”).
- **Delivery:** `/implement-spec` on a dedicated integrate branch (not on the critical path of `integrate/shell-startup-latency`). Fresh agent per ticket.
- **Replace-don’t-layer** on each ticket.

## Testing Decisions

- **01:** pure Play rule tests (Rejected Soft/Hard refuse all kinds; BeginAssignment exemptions); transport / locate / Queue regression; settle skips Rejected head.
- **02:** pure retention planner tests; prune/sweep callers pass keep set; no Weak Current for prune.
- **03:** SESSION released across Origin HTTP (mirror takeover/sync tests); `in_catalog` join; Shell Discover tests without `_normalizeUrl` membership path.
- **04:** table-driven mode tests; adding a row does not require ffi method name lists; existing releasing verbs still green.
- **05:** core unit for target planner; Shell Soft Skip uses hub/`playerState` field; arm window tests unchanged in spirit.

## Glossary status

CONTEXT does **not** yet carry **Play rule**, **File retention**, Soft Rejected "not armable", Discover `in_catalog`, or the core-chosen **Soft Skip** target: none is built. Tickets here that say CONTEXT already describes them are out of date. Each ticket lands its own term; the locked wording is in `git show 3a76309 -- CONTEXT.md`.

## Out of Scope / Refusals

- Redo of architectural-consistency 01–05 (Release Cache `ensure_complete`, Fill pass executor, takeover in core, Shell Transport apply, Catalog query view).
- Deleting thin `takeover.rs` / `settle_plan.rs` (pass deletion test; fold takeover phases into verb table rows in **04** only).
- Folding Artist listing into startup-latency 02 sync-finish spine.
- Splitting `hostExecutor` thread pool; Intent composer / visual polish.
- Changing Soft Reject File-keep duration or Metered rules.

## Work order

| ID | Slug | Blocked by |
|----|------|------------|
| 01 | play-rule | — |
| 02 | file-retention | 01 |
| 03 | artist-listing-session-incatalog | — (∥ 01–02; not startup-latency 02) |
| 04 | verb-routing-table | 03 + shell-startup-latency 02 |
| 05 | soft-skip-target-in-core | 04 |

## Related

- Architecture review HTML (local): `architecture-review-2026-12-31-161836.html` under `$TMPDIR`
- [shell-startup-latency](../shell-startup-latency/spec.md) — Peer rediscovery / headline SESSION-release (02)
- [architectural-consistency](../architectural-consistency/spec.md) — prior deepen (resolved)
- [shell-soft-skip](../shell-soft-skip/spec.md) — historical Soft Skip Shell policy
- CONTEXT: Play rule, File retention, Soft Rejected, Soft Skip, Discover
