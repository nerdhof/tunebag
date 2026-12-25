Status: resolved (all tickets 01–05 resolved)

# Architectural consistency — deepen shallow seams after Cache fill / Listening

## Problem Statement

Recent deepenings (Fill plan, Peer File serve, Cover hydrate, SequenceCommitter, Catalog maintenance, SoftSkipPolicy, resumeListening) left five shallow seams that still fight the glossary and each other:

1. **File acquisition** still lives on Cache fill, while CONTEXT **Release Cache** owns `ensure_complete` (peer then origin, stage → remux → commit). Stage/remux/cleanup is copied across Mix/Album × peer/origin paths.
2. **Fill pass** still mixes Fill plan outputs with slots, reaping, and spawn; a Release assigned to two Intents can get two workers in one iteration (deferred in cache-fill ticket 04).
3. **Takeover Playhead** is a Shell patch: fetch live Peer position, arm from stale Event-log Playhead, then `reportPlayhead`. Domain policy leaked across the Device core seam (remote-peer-playback chose Shell-side fetch deliberately).
4. **Shell transport apply** repeats “decode what core chose” on five paths with an `armCore` bool carrying verb meaning.
5. **Catalog reads** index raw CatalogState with the same unknown-intent / unknown-mix refusal at many call sites; position helpers sit beside the projection fold.

## Solution

One scratch with five tickets on two tracks plus a parallel Catalog cut:

| Track | Tickets | Outcome |
|-------|---------|---------|
| Cache | **01** → **02** | Release Cache owns File acquisition; Fill pass executor consumes Fill plan + mix-id dedupe |
| Listening | **03** → **04** | Takeover Playhead in Device core (+ ADR); one Shell transport-apply adapter |
| Catalog | **05** (∥) | Catalog query view over CatalogState |

Product fill, Listening, and Catalog behavior stay the same except takeover: Device core, not Shell, arms from the listening Peer’s **last-reported** Playhead. This is an ownership move, not wall-clock extrapolation, so a Peer that has played uninterrupted can still be up to one Playhead throttle window (~15 minutes) behind; that is accepted, with a non-durable decode tick as the follow-up if dogfood shows it matters ([ADR-0019](../../docs/adr/0019-takeover-playhead-in-core.md)). ADR-0018 remux gate stays on the File commit path. Peer meet stays core ([ADR-0011](../../docs/adr/0011-mtls-peer-meet-and-cache-file-share.md)); Shell stays decode ([ADR-0013](../../docs/adr/0013-flutter-shell-packaging.md)).

## User Stories

1. As a Device, I want File bytes made through one Release Cache path (peer then origin, seekable commit), so that remux and cleanup do not diverge across fill lanes.
2. As Cache fill, I want to decide who to fetch and whether origin is allowed, without owning staging or remux.
3. As a Device, I want one fill worker per Release per pass iteration even when the Release is on two Intents, so that we do not double-download.
4. As a listener taking over a Peer’s audible Current, I want Device core to arm from that Peer’s last-reported Playhead, so that takeover policy lives in one place (freshness is what the Peer last reported, not extrapolated).
5. As Shell, I want one transport-apply path for core’s chosen Release, so that advance verbs do not reimplement null / playing handling.
6. As a verb author, I want one Catalog query refusal wording for unknown Intent / Sequence / Release, so that raw map indexing stops proliferating.
7. As an agent author, I want CONTEXT Release Cache / Cache fill / Resume listening vocabulary to match the code after these tickets.

## Implementation Decisions

- **01 Release Cache `ensure_complete`:** peer-then-origin stage → remux → commit behind injected peer-bytes and optional origin adapters. Cache fill keeps Event `announce_presence` and assignment / Metered / origin gates (`should_continue`, `use_origin`). ADR-0018 unchanged.
- **02 Fill pass executor:** module owned by Cache fill; takes Fill plan actions; slots, reap, spawn, **dedupe by mix id** before spawn; calls Release Cache `ensure_complete`. Fill plan stays pure. Coalesce / `request_fill` / Metered flag stay on Cache fill.
- **03 Takeover in core:** one core path for become-audible on existing Current — sync yield + last-reported Peer Playhead **outside** Journal lock, then arm (fallback Event-log Playhead). Shell drops `_peerPlayheadForTakeover` and post-arm `reportPlayhead` patches (including `armCore: true` load paths). New ADR records the reopen of remote-peer-playback’s Shell-fetch choice.
- **04 Shell `_applyTransport`:** enum `stop` / `loadArmed` / `loadUnarmed` replaces the bool; one reply shape from core; SoftSkipPolicy-style extraction.
- **05 Catalog query view:** read-only view over `&CatalogState` (`intent` / `sequence` / `mix` / holder helpers → `Result` + one refusal string). Move `held_position_seconds` / `resume_position_seconds` / `bookmark_seconds` onto it. Fold `apply` stays pure.
- **CONTEXT:** glossary already names Release Cache `ensure_complete`; ticket 01 aligns code and any stale bullets. Ticket 03 links the new ADR from Resume listening / Playback bullets if wording must change.
- **Work order:** claim 01 then 02 on the Cache track; 03 then 04 on Listening; 05 anytime. Fresh agent per ticket preferred.

## Testing Decisions

- **01:** unit tests on Release Cache `ensure_complete` with fake peer/origin adapters (stage→remux→commit, cancel via `should_continue`); keep seekable/remux integration; Cache fill stops owning File-path assertions.
- **02:** executor tests with fake `ensure_complete` + Fill plan fixtures (incl. dual-Intent one-worker); Fill plan pure tests untouched.
- **03:** core tests (resume / play takeover arms from the Peer’s reported playhead; Journal unlocked during Peer call); Shell tests drop Peer-playhead-patch expectations.
- **04:** Shell unit tests through `_applyTransport` / fake core replies.
- **05:** query-view unit tests for refusal wording; verb tests keep behavior without depending on raw map indexing.
- **Replace-don’t-layer** on each ticket; no double-maintained policy suites.

## Out of Scope / Refusals

Parked or refused so a future architecture review does not re-litigate mid-flight:

- **CompanionProjection / Cache snapshot** out of Cache fill — deferred (cache-fill spec already parked this).
- **Origin-cookie emit** split out of fill — deferred (check ADR-0016 before revisiting).
- **Peer-nudge defer into `with_locked_listen` — refused.** Keep RAII `NudgeDeferGuard`; deferred fillup stores the guard until idle. Folding into the listen closure would nudge before background `SEQUENCE_BUILT`.
- **`playback.rs` advance/settle file split — refused as cosmetic.** Flake fixed in [deepen-listen 10](../deepen-listen-architecture/issues/10-previous-restore-prune-flake.md). Deepen is pure `settle_plan` in `tunebag-core` (not a file-only split).
- **`with_listen` lock-order / session-struct re-home — parked.** Optional later: measure whether inbound peer path without `hold()` rewrites the disposable Catalog snapshot per Event; only then ticket peer-`hold()` policy.
- No product change to Metered rules, Sequence fillup vs rebuild, or Peer meet auth.

## Further Notes

- Architecture review (2026-12-25) + grilling locked the five tickets, refusals, and ADR for 03 only.
- Continues Rust Cache fill deepen after [`.scratch/cache-fill/`](../cache-fill/spec.md) issues 04–06 (resolved). Dual-Intent double-spawn deferred note in cache-fill `04` is owned by ticket **02** here.
- Listening track reopens remote-peer-playback’s Shell-side live playhead fetch; see ticket **03** + ADR-0019.
