Status: wontfix

# Close companion paint seam

## Problem Statement

ViewSnapshotStore already owns confirmed section snapshots, the pending action overlay, and soft/hard refresh intake. Listeners still do not get paint from that hub the way CONTEXT and UI-ACTIONS describe. The companion only reacts to refresh signals, refetches, then builds DOM from the fetch payload while separately echoing pending chrome with imperative class mutators and reconcile scans. Reject, Un-reject, Drop, and Rate feedback therefore live in two places; soft+focus paths reimplement pending with reconcile helpers; Intent expand/collapse can repaint from a session list cache instead of the merged view. Authors cannot change “how pending looks” or “what a soft notice does to a focused editor” in one paint path, and contract tests still allow a refresh-only subscribe model.

## Solution

Close the companion paint seam: every view-notice section paints only from ViewSnapshotStore’s merged confirmed+pending view, driven by typed `view` events. Refresh handlers fetch and apply/patch only; they do not touch the DOM. Pending chrome (including Rate stars) comes solely from `cause: "pending"` paints in `pendingOnly` mode—no parallel mark/reconcile DOM helpers. Soft+focus keeps editor preservation via `pendingOnly` on soft replace; hard replace always full-paints. Section patch keeps today’s Cache/Playlog cell behavior as a full section paint from the patched view. One cutover for all view-notice sections, retargeted static contracts, and docs updated in the same change. No split of the companion into surface modules and no swipe-helper extract this pass.

## User Stories

1. As a listener, I want Reject pending chrome to appear from the store’s merged view, so that I am not depending on a one-off DOM class write that can drift from pending keys.
2. As a listener, I want Un-reject pending chrome to follow the same store→paint path as Reject, so that annotate recovery feedback stays consistent.
3. As a listener, I want Drop pending greying to appear from the store’s merged view on Playlog, Intents, and Cache where Drop pending is keyed, so that Drop does not keep a private immediate class path.
4. As a listener, I want Rate star pending chrome to read annotate pending from the merged view, so that Rate does not keep a long-lived widget-local busy flag as a second pending store.
5. As a listener, I want pending chrome to update without a full table remount when I act, so that scroll position and open editors are not thrown away for an overlay echo.
6. As a listener editing tags, I want a soft (view-notice) replace while focused to update pending chrome only, not remount the whole surface, so that Peer updates do not steal focus.
7. As a listener who just mutated, I want a hard replace to full-paint even if an editor is focused, so that committed Catalog values win over in-progress editor chrome when the product requires remount.
8. As a listener, I want pending for a section to clear when that section’s confirmed snapshot is applied, so that echo ends when authoritative REST state arrives.
9. As a listener, I want a failed annotate/Drop write to drop pending and repaint from the store, so that sticky fake chrome does not remain after player-notice errors.
10. As a listener watching Cache fill progress, I want `patch` view events to repaint Cache (and Playlog download cells) from the merged Cache view, so that progress stays on the same owner as replace.
11. As a listener, I want Catalog browse to paint from the merged mixes view after apply/patch, so that Reject pending and confirmed rows share one paint function.
12. As a listener, I want Playlog to paint from the merged playlog view, so that annotate and Drop pending are not bolted on after painting from raw fetch data.
13. As a listener, I want Intents to paint from the merged intents view, so that Sequence Drop pending and confirmed Sequence rows share one paint function.
14. As a listener expanding or collapsing Intent rows, I want the table to paint from `getView` intents (merged), so that session expand chrome does not resurrect a parallel list cache as the paint source.
15. As a listener, I want Player annotate chrome to paint from the merged player view, so that Reject/Rate on the Player kit match Playlog/Catalog.
16. As a listener, I want Peers, Activity, and pairing session surfaces to paint from their merged views after apply, so that every view-notice section shares one adapter shape.
17. As a listener, I want Cache soft+focus to still avoid disruptive remounts, while pending-only view events can still update Drop chrome when rows exist, so that focus policy and pending overlay do not fight.
18. As a listener toggling Catalog filters or other session chrome, I want repaint to still go through refresh→apply→view paint (hard when forcing remount), so that session UI outside the store does not invent a third paint entry.
19. As a listener, I want Soft/Hard Rejected visibility and ADR-0007 confirm-click behavior unchanged, so that closing the paint seam does not reopen Reject product rules.
20. As a listener, I want Drop and Queue product rules (ADR-0010 / ADR-0012) unchanged, so that only chrome ownership moves, not Sequence verbs.
21. As a listener, I do not want the companion to fold Events or become a second Catalog, so that ViewSnapshotStore stays snapshot+pending only.
22. As a listener, I want view notices to remain section-id invalidation plus REST refetch, so that Candidate B pushed payloads stay out of this pass.
23. As an agent author, I want `applySection` to require soft/hard strength, so that replace view events are explicitly `replaceSoft` or `replaceHard` with no silent default.
24. As an agent author, I want every `view` event to carry a cause (`pending` | `replaceSoft` | `replaceHard` | `patch`), so that paint mode selection sits at the store seam instead of a shadow hint map in the companion.
25. As an agent author, I want refresh handlers to fetch and apply/patch only, so that DOM ownership cannot fork inside the fetch function again.
26. As an agent author, I want one view subscriber per section to own all DOM for that section, so that locality for “how this surface looks” is one paint function with a mode flag.
27. As an agent author, I want `paint*(view, { mode: "full" | "pendingOnly" })` per section that needs soft+focus, so that reconcile helpers can be deleted instead of renamed.
28. As an agent author, I want `cause: "pending"` to always use `pendingOnly`, so that overlay updates never full-remount by accident.
29. As an agent author, I want `cause: "patch"` to use full section paint (Cache’s existing getView-based paint), so that we do not invent a third paint mode without a distinct behavior.
30. As an agent author, I want mark/reconcile/immediate Drop class helpers deleted, so that the dual pending path cannot regress by leftover call sites.
31. As an agent author, I want fetch coalescing to remain in the companion adapter this pass, so that closing paint does not block on a fetch-coordinator deepen.
32. As an agent author, I want the companion to stay one module file this pass, so that surface extraction is a follow-up deepen after the seam is real.
33. As an agent author, I want facade unit tests to lock cause tags and required apply strength without asserting DOM, so that the store seam stays cheap to verify.
34. As an agent author, I want static companion contract tests retargeted to require view subscribe and forbid dual pending chrome, so that CI encodes the closed seam.
35. As an agent author, I want Device ViewNoticeBus / SSE tests left alone unless wiring names force a touch, so that Device invalidation stays a separate seam.
36. As an agent author, I want `docs/UI-ACTIONS.md` updated in the same landing, so that subscribe→merged paint is described as implemented behavior (including cause/strength and paint modes).
37. As an agent author, I want CONTEXT ViewSnapshotStore wording sharpened if it still reads aspirational, so that glossary and code agree that surfaces paint from view events.
38. As a future native-client author, I want the ViewSnapshotStore role (confirmed, pending, refresh intake, typed view causes) documented without treating interim JS paint functions as the SDK, so that a native client can reimplement against the UI listener contract.
39. As an agent author, I want Player shell layout chrome (viewport fold / CSS vars) to stay outside ViewSnapshotStore, so that closing the paint seam does not absorb shell concerns.
40. As an agent author, I want shared swipe-helper extraction deferred, so that this pass does not mix packaging cleanup with seam closure.
41. As an agent author, I want a single cutover with no feature flag dual-path, so that refresh-only paint and view paint do not coexist.
42. As an agent author, I want the cutover gated on green facade tests plus retargeted contracts before merge, so that all-sections blast radius is verified.
43. As a listener Rate-ing while a soft notice arrives, I want clear-on-apply and pendingOnly soft+focus rules to remain well-defined, so that foreign notices do not leave sticky wrong stars without a rule.
44. As a listener, I want play/pause and other non-annotate pending that already uses the store overlay to paint through the same view path where section-relevant, so that we do not keep a third echo style for those verbs.
45. As an agent author, I want Intent session expand/collapse state to remain outside the store, so that only the snapshot source for paint moves to getView.

## Implementation Decisions

- **Deepen target:** Close the companion paint seam on the existing ViewSnapshotStore hub; do not introduce a second companion state module.
- **ViewSnapshotStore interface extensions:**
  - `applySection(section, snapshot, { strength: "soft" | "hard" })` — strength required; clears that section’s pending; publishes a `view` event with `cause: "replaceSoft"` or `cause: "replaceHard"`.
  - `patchSection` — same merge semantics as today (does not clear pending); publishes `cause: "patch"`.
  - `setPending` / `dropPending` — publish `cause: "pending"` (entityId on the event as today when scoped).
  - `view` event shape: `{ type: "view", cause: "pending" | "replaceSoft" | "replaceHard" | "patch", section, view, entityId? }`.
  - Refresh events unchanged: `{ type: "refresh", section, mode: "soft" | "hard" }`.
- **Companion adapter responsibilities:**
  - On `refresh`: coalesce/fetch as today; call `applySection` with strength derived from soft vs hard/`force`; or `patchSection` for Cache progress; no DOM in the fetch path.
  - On `view`: sole DOM owner; call section `paint*(mergedView, { mode })`.
  - Mode mapping: `pending` → `pendingOnly`; `replaceHard` → `full`; `replaceSoft` + focusInside → `pendingOnly`, else `full`; `patch` → `full` (Cache paint from merged view, including Playlog cell patch from Cache snapshot as today).
  - `pending` never full-remounts.
- **Delete dual pending chrome:** remove mark/clear Reject/Un-reject DOM helpers, reconcile annotate/Drop chrome scanners, and mutation-path immediate Drop pending class writes. Pending UX is store publish → paint only.
- **Rate:** annotate Rate pending stays on the store; star widgets do not own long-lived busy state after click; paint syncs star chrome from merged view.
- **All view-notice sections:** mixes, playlog, intents, peers, cache, activity, pairing_session, player — paint from merged view after apply/patch, not from the raw fetch payload.
- **Session UI:** filters, expanded Intent rows, Rejected toggles remain outside the store; Intent expand/collapse still session-local but table paint reads merged intents view.
- **Fetch coalescing:** remains in the companion adapter; not moved into ViewSnapshotStore; fetch-coordinator module deferred.
- **Packaging:** no extract of playlog/annotate/sequence surface modules; no shared swipe adapter extract this pass.
- **Shell chrome:** Player fold / layout CSS remains outside ViewSnapshotStore.
- **Device seams unchanged:** ViewNoticeBus, DeviceAgent section marking, SSE observe-only section ids, UI listener REST. ADR-0007 / 0010 / 0011 / 0012 not reopened.
- **Docs:** update UI-ACTIONS reactivity rules for typed view causes, required apply strength, refresh=fetch-only, view=paint, paint modes, and deletion of dual pending chrome; sharpen CONTEXT ViewSnapshotStore if needed in the same landing.
- **Cutover:** single landing, all sections; no long-lived dual-path flag.
- **Native clients:** document the store role (including view causes); do not treat companion paint functions as a portable SDK.

## Testing Decisions

- **Good tests** assert external behavior at the chosen seams: given store operations, subscribers observe the right `view` causes and merged state; given companion wiring, contracts prove paint is view-driven and dual pending chrome is gone. Do not assert DOM nodes in facade tests. Do not lock internal helper names beyond what contracts must forbid for regress.
- **Primary seam:** ViewSnapshotStore public facade (existing). Extend facade unit tests for required apply strength, `cause` on publish for pending/replaceSoft/replaceHard/patch, pending clear on apply, patch does not clear pending, entity-scoped pending publish. Prior art: existing ViewSnapshotStore facade unit tests and the Python wrapper that loads them.
- **Secondary seam:** companion static contract tests (existing string-scan / wiring style). Retarget to require `view` subscription for paint sections, forbid refresh-only subscribe as the sole surface binding, forbid mark/reconcile dual pending helpers, keep soft/hard refresh intake via the store. Prior art: view-notice refresh contract tests, annotate/drop pending store contracts, cache patch contracts from the ViewSnapshotStore cutover.
- **Not seams for this work:** browser e2e; CatalogJournal / projection; DeviceAgent notice-mark locality; Cache fill; CompanionProjection of Cache cell fields on the Device.
- **Gate:** facade tests + retargeted contracts green before merge; replace-don’t-layer any contracts that still encode refresh-only paint or imperative pending chrome.

## Out of Scope

- Splitting the companion into per-surface modules (playlog surface, annotate controller, sequence actions).
- Shared swipe adapter extract for Catalog Queue / Playlog Drop / Intent play.
- Moving fetch coalescing into ViewSnapshotStore or a new fetch-coordinator module.
- Browser or e2e DOM paint tests.
- SSE payload enrichment / pushed Catalog patches (Candidate B).
- Durable companion view state across reload.
- PeerMeetRegistry, Cache fill orchestration, Sequence mutation coordinator, and other architecture-review candidates.
- Reopening ADR-0007, ADR-0010, ADR-0011, or ADR-0012.
- Folding Player shell layout chrome into ViewSnapshotStore.
- Putting expanded-row or filter session state into ViewSnapshotStore.

## Further Notes

- Architecture review candidate: “Close companion paint seam” (Strong; local-substitutable). Follows the landed ViewSnapshotStore cutover; this spec closes the documented subscribe→merged-paint loop the hub made possible.
- Grilling locked: view-subscriber owns all DOM; refresh fetch-only; flat `cause` field; required apply strength; Rate on store→paint; Intent expand via merged view; single cutover; docs in the same change.
- Deletion test: mark/reconcile helpers should vanish complexity into one paint path—not reappear as a parallel “chrome” module.
- Follow-ups (not this spec): surface module extract for locality; swipe packaging; fetch-coordinator if coalesce keeps leaking across surfaces.

## Answer

Product UI is Flutter Shell; Python companion removed in python-sunset. No further companion chrome parity.
