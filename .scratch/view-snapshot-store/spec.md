Status: wontfix

# ViewSnapshotStore — companion state → UI hub

## Problem Statement

On the Device, Event log → Catalog projection and ViewNoticeBus invalidation are clear. In the companion UI, freshness and action feedback are not: section notices fan into many ad-hoc refresh paths, mutation handlers force-remount in parallel, and immediate feedback (rating pending, reject grey, Drop greying, play/pause flip, Cache progress patches) lives as scattered Sets and kit-local flags. Listeners get inconsistent “did my Rate stick?” chrome; authors cannot change reconcile rules in one place; tests string-scan a monolith instead of driving one module interface.

## Solution

Introduce **ViewSnapshotStore**: one companion-local module that is the subscribe hub for UI section state. It holds last-fetched confirmed section snapshots from the UI listener, a pending action overlay for immediate feedback, soft (view notice) vs hard (user mutation) refresh intake, full section replace plus section patch (Cache progress), and publish to subscribers by section and optional entity key. Surfaces paint merged confirmed+pending view state and own only DOM / focusInside remount. DeviceAgent and ViewNoticeBus stay the Device invalidation seam; the companion never re-folds the Event log or becomes a second Catalog. All notice sections cut over in one landing. Native clients share the *role* later, not these JS files.

## User Stories

1. As a listener, I want Rating a Release to show immediate pending feedback on stars, so that the control feels responsive before Catalog apply finishes.
2. As a listener, I want that pending Rating chrome to clear when the confirmed Catalog/Playlog snapshot arrives, so that I see authoritative Catalog state without a full page reload.
3. As a listener, I want pending Rating to look distinct from confirmed Rating, so that I can tell echo from committed Catalog.
4. As a listener, I want Reject confirm-click pending chrome to live in the same overlay model as Rating, so that annotate feedback is consistent across Catalog browse, Playlog, and Player.
5. As a listener, I want Un-reject pending chrome to use the same overlay model, so that recovery actions behave like other annotate verbs.
6. As a listener, I want Drop from sequence pending greying to use the same overlay keys, so that Drop does not keep a private Set forever.
7. As a listener, I want play/pause button flip pending to reconcile through the same hub where it is section-relevant, so that Player chrome does not invent a third pending system.
8. As a listener, I want a failed Rate/Reject/Drop POST to drop pending and show the usual player-notice error, so that the UI does not stick in a fake committed state.
9. As a listener, I want view notices for `mixes` to refresh Catalog browse through the store, so that Peer ingest and local writes converge the same way.
10. As a listener, I want view notices for `playlog` to refresh Playlog through the store, so that assignment and Last heard changes appear live.
11. As a listener, I want view notices for `intents` to refresh Intents through the store, so that Sequence and Assignment changes appear live.
12. As a listener, I want view notices for `peers` to refresh Peers through the store, so that trust and candidates stay current.
13. As a listener, I want view notices for `cache` to refresh Cache through the store, so that fill status stays current.
14. As a listener, I want view notices for `activity` to refresh Activity through the store, so that notes do not bypass the hub.
15. As a listener, I want view notices for `pairing_session` to refresh pairing chrome through the store, so that dual-confirm stays notice-driven.
16. As a listener, I want view notices for `player` to refresh Player through the store, so that transport state stays notice-driven between local seek ticks.
17. As a listener, I want SSE connect/reconnect to drive one full refresh of all view sections through the store, so that cold load and reconnect match today’s contract.
18. As a listener with multiple tabs on this Device, I want each tab’s store to follow the same notice → snapshot path, so that every attached UI converges.
19. As a listener editing tags, I want soft (notice) refreshes not to blow away my focused editor, so that Peer updates do not steal focus.
20. As a listener who just Rated, I want hard (mutation) refresh to remount affected surfaces when needed, so that editors show committed Catalog values.
21. As a listener watching origin fill, I want Cache progress to patch confirmed Cache/Playlog cells via the store without a full Playlog remount every tick, so that progress stays smooth.
22. As a listener, I want section patch and section replace to share one confirmed-state owner, so that progress does not bypass the hub forever.
23. As a listener, I want Catalog browse filters (e.g. Rejected) to stay outside the store, so that view chrome is not confused with Catalog snapshots.
24. As a listener, I want Soft/Hard Rejected visibility rules to keep using Catalog `rejected_at` on snapshots, so that ADR-0007 is unchanged.
25. As a listener, I do not want the companion to consume the Event log, so that CatalogJournal remains the only fold.
26. As a listener, I do not want view notices to carry full Catalog patches in this pass, so that Device transport stays section-id invalidation plus REST snapshots.
27. As an agent author, I want one public ViewSnapshotStore facade, so that pending/fetch file splits are not three public interfaces.
28. As an agent author, I want pending keys shaped `(section, entityId, verb)`, so that Rate and Reject on the same Release do not clobber each other.
29. As an agent author, I want pending cleared when the section’s confirmed snapshot is applied, so that reconcile stays simple for v1.
30. As an agent author, I want soft vs hard refresh mode on the facade, so that notice vs mutation intent is explicit without the store owning DOM.
31. As an agent author, I want surface adapters to own focusInside remount decisions, so that the store interface stays data-plane only.
32. As an agent author, I want facade unit tests without a browser, so that pending/reconcile/subscribe regressions are cheap.
33. As an agent author, I want existing static JS contract tests retargeted to require store wiring, so that CI does not assert the old shallow refresh ownership.
34. As an agent author, I want Device ViewNoticeBus and SSE tests left alone unless wiring names change, so that Device invalidation stays a separate seam.
35. As an agent author, I want `docs/UI-ACTIONS.md` updated in the same landing as the store, so that the companion reactivity contract matches the hub.
36. As an agent author, I want CONTEXT.md ViewSnapshotStore vocabulary respected in code and docs, so that Catalog and companion view state stay distinct terms.
37. As a future native-client author, I want the ViewSnapshotStore *role* documented without depending on these JS files, so that a native app can reimplement against the same UI listener contract.
38. As a listener, I want Sync to remain Event-log pull + fill, not a fake reload UI, so that freshness stays on notices + store.
39. As a listener, I want PLAYHEAD Events to continue not storming Catalog UI remounts, so that live position stays on Player ticks and player notices.
40. As a listener, I want Activity notices to refresh Activity only (not Cache), so that existing anti-storm rules survive the cutover.
41. As an agent author, I want all view sections cut over in one landing, so that two refresh architectures do not coexist.
42. As an agent author, I want the cutover gated on green facade tests plus retargeted contract tests before merge, so that all-sections blast radius is verified.
43. As a listener Rate-ing while a Peer sync applies, I want my pending overlay to survive until my section snapshot apply clears it, so that foreign notices do not leave sticky wrong stars without a defined rule (clear-on-section-apply).
44. As a listener, I want Queue / Switch to intent / Mark played mutation refresh paths to enter the store as hard refresh, so that Intent and Playlog verbs share one intake.
45. As a listener, I want Metered and Fill all / Fill now outcomes that already mark view sections to flow through the store like other notices, so that Cache/Intents stay consistent.

## Implementation Decisions

- **Module name:** ViewSnapshotStore (CONTEXT glossary). Companion-local; not Catalog projection; not Event log.
- **Primary interface (one public facade):** soft/hard refresh intake by section; apply confirmed section snapshot (replace); apply section patch (merge into confirmed); set/clear pending by `(section, entityId, verb)`; subscribe/unsubscribe by section and optional entity key; read merged view for a slice. Internal packaging may split store / pending / fetch helpers; those are not separate public seams.
- **Confirmed state:** last-fetched REST section DTOs for every `UIViewSection` the companion already knows (`mixes`, `playlog`, `intents`, `peers`, `cache`, `activity`, `pairing_session`, `player`).
- **Pending overlay:** immediate action echoes only; merged into what subscribers see; cleared when that section’s confirmed snapshot is applied; on write HTTP failure, drop that pending entry and let adapters show player-notice errors (no confirmed-snapshot clone/rollback).
- **Refresh modes:** `soft` = view-notice path (adapters preserve focusInside); `hard` = post-mutation path (adapters may force remount). Store does not touch the DOM.
- **Transport unchanged:** UI listener REST for mutations and snapshots; SSE view notices remain observe-only section ids. No pushed Catalog payloads in this pass (Candidate B deferred).
- **Device seams unchanged:** CatalogJournal, projection apply, ViewNoticeBus coalesce, DeviceAgent section marking, and SSE endpoint stay as today unless a name wiring update is required for tests.
- **Cutover:** all view sections route through the store in one landing; no long-lived dual-path flag.
- **UI chrome outside the store:** Catalog Rejected filter, name filters, expanded rows, and similar session UI toggles stay outside confirmed snapshots.
- **Docs:** update companion reactivity contract (`docs/UI-ACTIONS.md`) in the same change set; keep ADR-0007 / Event-log ADRs; do not reopen ADR-0011 split listeners.
- **Native clients:** document the role only; do not treat the interim JS facade as a portable SDK.

## Testing Decisions

- **Good tests** assert external behavior of the facade: given notices/actions/fetch results, subscribers observe the right merged state and pending lifecycle. Do not assert internal helper file structure or DOM nodes in facade tests.
- **Primary seam:** ViewSnapshotStore public facade (new). Highest seam for pending, soft/hard, replace, patch, subscribe.
- **Secondary seam (existing):** static companion contract tests that today string-scan refresh wiring — retarget to require store-mediated refresh; keep DeviceAgent notice drain / SSE tests as-is where behavior is unchanged.
- **Not a seam for this work:** CatalogJournal/projection; browser e2e; Device notice-mark locality refactors.
- **Prior art:** view-notice refresh contract tests, SSE UI refetch string contracts, annotate-submit hang / cache-push notice JS scans, DeviceAgent `drain_view_notices` / subscribe tests in the notice-bus suite.
- **Gate:** facade unit coverage for pending key isolation, clear-on-section-apply, failure drop, soft vs hard intake signaling, section patch vs replace; plus green retargeted companion contract scans before merge.

## Out of Scope

- Enriching SSE with state patches or full section payloads (pushed-state hub / Candidate B).
- Consolidating DeviceAgent local vs foreign notice-mark control points (Candidate C).
- Replacing CatalogJournal or Catalog projection.
- Framework migration (React/Svelte/etc.).
- Final visual design language for pending vs confirmed beyond wiring state adapters can already express (e.g. existing `is-pending` / grey patterns).
- Making ViewSnapshotStore durable across reload (session-only; reconnect full refresh remains).
- Changing Soft Reject timers, Skip delay agent-only behavior, or Playhead notice exclusion policy.

## Further Notes

- Architecture review artifact (local temp HTML) compared snapshot-store vs pushed-state; this spec locks Candidate A.
- Grilling locked: all-sections cutover; `(section, entityId, verb)` pending keys; clear pending on section snapshot apply; failure drops pending; one public facade over multi-file internals; UI-ACTIONS update in-landing; section patch for Cache progress.
- Prefactor opportunity before fat cutover: extract facade + pending + fetch behind tests while a thin adapter still calls today’s refresh helpers, then swing all sections — only if a ticket breakdown needs a green intermediate; the product decision remains single landing without a user-facing dual path.

## Answer

Product UI is Flutter Shell; Python companion removed in python-sunset. No further companion chrome parity.
