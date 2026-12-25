Status: 01–03 resolved (Python); Rust follow-on 04–06 resolved

# Cache fill — deepen fill policy behind one module

## Problem Statement

Filling the Cache for local assignments works, but the policy and the pass live inside DeviceAgent alongside Playback, Peer meet, Catalog verbs, and companion projections. Urgency ordering, actionable gating (peer supply vs Metered / preferred-origin), coalesce / single-flight, Fill now / Fill all, peer fill nudges, and session-local loading / `failed` chrome are hard to change without editing a multi-thousand-line hub. Release Cache already owns File I/O (`ensure_complete`); callers and tests still have to learn DeviceAgent internals to reason about fill. Origin gating is evaluated on more than one path. Authors bouncing between Catalog maintenance kicks and agent helpers lack one interface to test.

## Solution

Introduce **Cache fill**: one device-local module that plans and runs filling the Cache. It owns urgency, actionable gating, the fill pass (coalesce / single-flight / download pool), Fill now / Fill all overrides, peer fill nudges after a successful fetch, and session-local loading / `failed` status. It reads Metered and the current Release from the Device via ports; File I/O stays on Release Cache; live Peer handles come from an injected Peer meet port; origin download construction is an injected port (no Source ownership inside Cache fill). DeviceAgent keeps the Metered flag and exposes today’s `request_fill` / `fill_caches` / wait helpers as thin delegates so Catalog maintenance, UI listener, Peer listener, and CLI stay stable. Companion Cache/Playlog row projection and Cover hydrate stay out of this module.

## User Stories

1. As a Device, I want background Cache fill to keep fetching the soonest-needed actionable assigned Release until none remain, so that assignments become playable without a manual Fill.
2. As a Device on Metered, I want origin fetches limited to the current Release plus one ahead per Intent, so that cellular data stays capped.
3. As a Device on Metered, I want peer File copies to ignore the Metered origin cap, so that Peer meet still fills Cache freely.
4. As a listener, I want Fill now on one Intent to origin-fill that Intent to full device hours for one pass, so that I can override Metered for that Intent.
5. As a listener, I want Fill all to origin-fill every Intent to full device hours for one pass, so that I can override Metered globally once.
6. As a Device, I want Metered-beyond-window and preferred-peer-wait gaps to stay pending (idle) until a re-kick, so that fill does not busy-loop on deferred work.
7. As a Device, I want re-kicks from play, current Release change, unmetered, peer cache, connect, and Catalog maintenance to resume fill, so that deferred gaps eventually fill.
8. As a Device, I want preferred-origin wait when a higher-priority live Peer’s assignment includes the Release but that Peer lacks bytes, so that the right Device origin-fetches.
9. As a Device that just origin-fetched a Release peers were waiting on, I want those Peers nudged to request fill, so that peer-copy handoff continues.
10. As a Device, I want Rejected Releases skipped for fill even if a stale assignment still lists them, so that Reject stays ineligible.
11. As a Device, I want Played/Skipped Releases that remain on a local assignment re-fetched if missing, so that long-budget tails stay playable.
12. As a Device, I want one bad origin URL not to abort the whole fill pass, so that other Releases still fill.
13. As a listener, I want a session-local fill error to surface as Cache status `failed` (not Event log), so that I can see what broke without polluting Catalog.
14. As a listener, I want loading progress during an origin fetch to update Cache/Playlog chrome, so that fill feels live.
15. As a Device, I want concurrent origin downloads capped per Platform, so that one Platform does not starve others unfairly relative to today’s behavior.
16. As a Device, I want peer copies not to consume origin download slots, so that Peer meet throughput stays independent of origin caps.
17. As a Device, I want a single fill pass in flight with coalesce of follow-up overrides, so that Catalog maintenance and UI kicks do not race two pools.
18. As Catalog maintenance, I want to kick Cache fill after Sequence rebuild/fillup the same way as today, so that Played / Skipped / Reject / sync paths keep filling.
19. As the UI listener, I want `request_fill` / fill-now / fill-all HTTP verbs to keep working without learning a new module, so that companion and tests stay stable.
20. As the Peer listener, I want peer `POST` fill/sync nudges to keep reaching fill via DeviceAgent delegates, so that ADR-0011 meet behavior is unchanged.
21. As a Device, I want live Peer handles discovered once per fill pass (via port), so that meet cost is not paid per Release.
22. As a Device mid-fill, I want assignment re-read each step so a peer rebuild mid-download does not keep fetching Releases the Cache UI no longer lists, so that fill tracks live Catalog.
23. As a Device at end of a fill pass, I want prune of unassigned Files and intent-folder refresh under the usual view-notice batching, so that disk and folders match assignments.
24. As an agent author, I want fill policy out of DeviceAgent’s deep surface, so that Playback and Peer meet edits do not collide with fill churn.
25. As an agent author, I want Release Cache to keep owning `ensure_complete` only, so that File layout stays one module.
26. As an agent author, I want Cache fill tests against one module interface with fake ports, so that Metered / preferred-origin / coalesce bugs are cheap to lock.
27. As an agent author, I want existing DeviceAgent-heavy fill policy assertions moved onto Cache fill (replace-don’t-layer), so that CI does not double-maintain the same rules.
28. As an agent author, I want slim DeviceAgent wiring tests for delegates, so that HTTP and maintenance still prove they reach Cache fill.
29. As an agent author, I want CONTEXT **Cache fill** vocabulary respected in code and docs, so that DeviceAgent is not described as the fill-policy owner.
30. As a Device, I want Cover hydrate to remain outside Cache fill, so that cover peer-pull stays a separate path this pass.
31. As a companion author, I want Cache/Playlog row projection (`release_cache_ui_fields` / `cache_groups`) left on DeviceAgent for now, so that CompanionProjection can deepen later without blocking fill.
32. As a Device, I want Metered flag ownership to stay on the Device/agent, so that Cache fill only reads Metered through ports.
33. As a Device, I want origin fetch construction (Source / yt-dlp) behind an `origin_fetch_for` port, so that Cache fill does not import Source.
34. As a Device, I want Peer discovery/meet outside Cache fill, so that PeerMeetRegistry can deepen later without this cut depending on it.
35. As a listener, I want fill behavior under Metered, Fill now, Fill all, and HTTPS PeerHandle parity to match today’s tests, so that the deepen is behavior-preserving.
36. As an agent author, I want Catalog maintenance’s BoundMaintenance to keep calling DeviceAgent fill entrypoints (delegates), so that maintenance ports do not churn this pass.
37. As a Device on boot/connect, I want `request_fill` to still start background fill, so that cold start matches today.
38. As a Device, I want view-section marks for Cache/Playlog during download start/end/failure to keep firing via an injected mark port, so that ViewNoticeBus / ViewSnapshotStore stay fed.
39. As an agent author, I want no change to split UI/Peer listeners or mTLS Event pull, so that ADR-0011 is not reopened.
40. As an agent author, I want SequenceProvisioner and CatalogJournal left alone, so that fill deepening does not relitigate Event append seams.

## Implementation Decisions

- **Module name:** Cache fill (CONTEXT glossary). Device-local; not Release Cache; not Catalog maintenance; not Cover hydrate.
- **Primary interface:** `request_fill` (async / coalesce), `fill_caches` (sync pass with Fill now / Fill all overrides), `wait_for_fill`, `fill_in_progress`, and read access to session loading / `failed` state needed by remaining DeviceAgent chrome. `fill_now` / `fill_all` remain thin wrappers (on DeviceAgent and/or Cache fill) over `fill_caches` overrides.
- **Ports bundle:** one `CacheFillPorts` Protocol/dataclass constructed by DeviceAgent: catalog/assignment/intent reads; local File presence and Release Cache `ensure_complete`; Metered + current Release + this Device id/priority; `live_peer_handles`; `origin_fetch_for(mix_id)`; prune unassigned + refresh intent folders; mark view sections; `note`.
- **Peers:** Cache fill never discovers or meets Peers; it only consumes `live_peer_handles()` (agent supplies today’s discovery; future PeerMeetRegistry can replace the port body).
- **Origin:** Cache fill decides whether to pass an origin fetch into Release Cache based on preferred-origin / Metered; construction of the fetch object is the port’s job.
- **End of pass:** Cache fill invokes prune + intent-folder refresh (+ view-mark batching as today) through ports — same ordering as the current fill body tail.
- **DeviceAgent:** Metered flag + thin delegates for existing callers (Catalog maintenance, UI/Peer HTTP, CLI, play/connect/unmetered kicks). No BoundMaintenance redesign.
- **Release Cache:** unchanged ownership of completeness / staging / `ensure_complete`.
- **CONTEXT:** Cache fill glossary already updated; Release Cache and Catalog maintenance bullets already point at Cache fill.
- **ADR:** preserve ADR-0011 (split listeners, mTLS meet, pull-style File share). No new ADR required for this deepen unless implementation discovers a surprising irreversible trade-off.

## Testing Decisions

- **Good tests** assert external behavior of Cache fill: given ports (catalog, peers, metered, origin factory, Release Cache fake), the pass fetches the right Releases in the right order, respects Metered / overrides / preferred-origin wait, coalesces, records `failed`, and invokes prune/folder ports at end. Do not assert DeviceAgent private helper layout.
- **Primary seam:** Cache fill public interface with fake `CacheFillPorts` (new). Highest seam for policy + pass.
- **Secondary seam (existing):** slim DeviceAgent wiring that delegates `request_fill` / `fill_caches`; keep HTTP fill/sync smoke where it only proves routing.
- **Reuse:** Release Cache tests stay on `ensure_complete`; do not re-test File layout inside Cache fill suites.
- **Replace-don’t-layer:** move policy assertions from DeviceAgent-centered suites (`test_fill_caches`, `test_metered_origin_downloads`, `test_fill_policy_http_parity`, relevant parts of `test_intent_fill_api` / `test_catalog_maintenance`) onto Cache fill; delete redundant agent-level policy tests once green on the module.
- **Prior art:** fill cache ordering/peer/origin suites; metered override suites; HTTPS PeerHandle fill parity; maintenance → fill wiring tests.
- **Gate:** Cache fill unit/integration coverage for urgency order, actionable gating, Metered + Fill now/Fill all, preferred-origin wait + nudge, coalesce, failure isolation, end-of-pass prune/folder ports; plus green slim agent/HTTP wiring before merge.

## Out of Scope

- CompanionProjection / consolidating `release_cache_ui_fields` and `cache_groups`.
- PeerMeetRegistry / moving pairing or meet discovery into its own module (port only).
- Cover hydrate / peer-then-origin cover parity inside the fill pass.
- Folding urgency or Metered caps into Release Cache.
- BoundMaintenance calling Cache fill directly (skipping DeviceAgent delegates).
- Changing Metered product rules, Soft Reject, or Sequence fillup vs rebuild (ADR-0009).
- Reopening ADR-0011 listener or auth model.
- Enriching SSE with fill payloads.

## Further Notes

- Architecture review + grilling locked: Cache fill module; owns policy + pass + session loading/failed; DeviceAgent thin delegates; peers and origin via ports; prune/folders at end of pass via ports; replace-don’t-layer tests; CONTEXT updated before code.
- Rust deepen follow-on (2026-12-25): issues `04` Fill plan, `05` Peer File serve adapter, `06` Cover hydrate module (06 lifts Cover hydrate out of the original Out of Scope for that cut only). Blocked by remote-peer-playback `04`. Further File-acquisition / fill-pass deepen: [`.scratch/architectural-consistency/`](../architectural-consistency/spec.md) tickets 01–02.
- Soft edge left as implementation detail: exact member list of `CacheFillPorts` may be tightened while keeping the Protocol bundle shape.
- Prefactor: extracting ports + moving the pass behind delegates can land as a green intermediate before deleting agent-private helpers, as long as behavior stays identical.
- Preferred-origin (2026-12-25): wait blocks origin-only starts; origin fallback after a failed Peer copy is allowed (Rust B). Metered still blocks both.
