Status: ready-for-agent

# SequenceCommitter — collapse Sequence commit ceremony

## Problem Statement

Drop, Queue, Sequence rebuild, and Sequence fillup all share the same journal ceremony (hold → SequenceProvisioner drafts → append → prune → often `request_fill`), but that stack is copy-pasted across DeviceAgent verbs and Catalog maintenance ports. SequenceProvisioner already drafts Events deeply; Catalog maintenance already chooses rebuild vs fillup by reason. The wiring bugs (ordering, nested hold, refuse-live-current) live in a multi-thousand-line hub. Authors cannot test the ceremony without standing up DeviceAgent, and BoundMaintenance still points at agent private rebuild/fillup helpers.

## Solution

Introduce **SequenceCommitter**: one device-local module that owns Drop and Queue end-to-end (validate → trim/`place_in_sequence` → commit spine) and the Sequence commit spine for rebuild/fillup. SequenceProvisioner stays draft-only. Catalog maintenance ports invert onto SequenceCommitter. DeviceAgent keeps `defer_auto_sync` and view-notice batching outside the spine and exposes thin Drop/Queue facades so UI listener / HTTP stay stable. No durable Drop/Queue Events (ADR-0010 / ADR-0012).

## User Stories

1. As a listener, I want Drop to remove a Release from one Intent’s Sequence without Played / Skipped / Reject, so that I can reshape the upcoming queue without sticky exclusion.
2. As a listener, I want Drop to refuse the live current Release for that Intent, so that I use Skip instead of breaking playback.
3. As a listener, I want Drop to keep remaining queued order and only append draws if device hours need it, so that fillup matches Played/Skipped/Reject behavior.
4. As a Device, I want Drop to commit via existing SEQUENCE_BUILT / ASSIGNMENT Events only, so that peers see the result without a Drop Event.
5. As a listener, I want Queue front/back on a matching Intent without switching playback, so that I can place a Release without Play now.
6. As a listener, I want Queue front while that Intent has a live current to insert next (after current), so that Playlog and auto-continue see it.
7. As a listener, I want Queue to move a Release already in the Sequence, so that place is idempotent in position.
8. As a listener, I want Queue to refuse Rejected Releases and the live current Release, so that Reject and Skip stay the right verbs.
9. As a Device, I want Queue to commit via Sequence fillup drafts only (no Queue Event), so that ADR-0012 holds.
10. As Catalog maintenance, I want Played / sticky Skipped / Reject to run Sequence fillup through SequenceCommitter, so that ceremony locality matches Drop/Queue.
11. As Catalog maintenance, I want Intent upsert / Un-reject / artist delete / regenerate paths to rebuild through SequenceCommitter, so that rebuild wiring is not agent-private.
12. As Catalog maintenance, I want INTENT_UPSERT rebuild to run under the caller’s open journal hold, so that export never sees a half-written Intent + Sequence.
13. As a Device, I want Drop/Queue HTTP replies not blocked on origin downloads, so that companion refresh stays snappy (async `request_fill` after prune).
14. As a Device, I want rebuild-all / fillup-all to open one hold, apply all Intent drafts, then prune once, so that disk matches assignments atomically with Sequence Events.
15. As a Device on routine sync, I want rebuild-unfilled to skip the view-notice batch when nothing needs rebuild, so that nested empty batches do not delay local write notices.
16. As a Device, I want rebuild-unfilled to re-check need under the lock, so that a peer fill mid-pass does not double-rebuild.
17. As an agent author, I want SequenceProvisioner to stay draft-only (no prune, no Cache fill, no journal hold), so that CONTEXT depth stays intact.
18. As an agent author, I want SequenceCommitter to own hold + append of those drafts + prune (+ `request_fill` where today’s Drop/Queue/ceremony does), so that one interface replaces four copy-pastes.
19. As an agent author, I want two clear interfaces — apply-under-hold vs commit-opens-hold — so that nested `hold()` never appears.
20. As an agent author, I want BoundMaintenance / MaintenanceActions to call SequenceCommitter, so that agent `_rebuild_*` / `_fillup_*` pass-throughs can die.
21. As an agent author, I want DeviceAgent Drop/Queue facades to only wrap defer-auto-sync + view-notice batch then call SequenceCommitter, so that host policy stays on the agent.
22. As an agent author, I want tests at the SequenceCommitter interface with fake ports, so that refuse-live-current and ceremony order are cheap to lock.
23. As an agent author, I want existing Drop/Queue HTTP and agent integration tests kept as routing proof, so that companion contracts do not regress.
24. As an agent author, I want Catalog maintenance policy tests to bind fakes to SequenceCommitter-shaped ports, so that reason→rebuild/fillup stays tested without agent privates.
25. As an agent author, I want CONTEXT to name SequenceCommitter beside SequenceProvisioner and Catalog maintenance, so that AI and humans navigate the same vocabulary.
26. As a Device, I want pure `build_sequence` / `fill_sequence` / `place_in_sequence` / `assign_by_budget` to remain in the Sequence helpers module, so that math stays pure and shared.
27. As a Device, I want unknown Intent / missing Sequence / non-member Drop / non-matching Queue to raise the same error classes as today, so that HTTP status mapping stays stable.
28. As a Device, I want prune of unassigned Files after Drop/Queue/rebuild/fillup commits that prune today, so that Cache disk tracks assignments.
29. As a Peer, I want Sequence/Assignment Events from Drop/Queue/fillup/rebuild to merge under existing LWW rules, so that multi-device Catalog stays coherent.
30. As an agent author, I want no change to Catalog projection merge rules, so that ADR-0001 locality is untouched.
31. As an agent author, I want PlaybackDirector / Playback supervision transport left out of this pass, so that Sequence deepen ships alone.
32. As an agent author, I want Cover hydrate, Peer meet, and companion ViewSnapshotStore left alone, so that this deepen does not sprawl.
33. As a listener, I want Drop/Queue companion pending and hard refresh behavior unchanged, so that UI-ACTIONS stays valid.
34. As a Device, I want INTENT_UPSERT still append Intent then rebuild under one hold when that path runs today, so that atomicity is preserved.
35. As a Device, I want MARK_PLAYED / SKIP_COMMIT / REJECT_COMMIT to keep async `request_fill` after fillup (policy in Catalog maintenance), so that natural-end ContinueTo and UI verbs stay unblocked.
36. As a Device, I want SYNC / PEER_INGEST / ARTIST_INGEST rebuild-unfilled semantics (including `include_underfilled`) preserved through SequenceCommitter, so that Explore wipe healing and ingest fill still work.
37. As an agent author, I want replace-don’t-layer: delete tests that only poke deleted agent private rebuild helpers once SequenceCommitter coverage is green, so that CI does not double-maintain wiring.
38. As an agent author, I want SequenceCommitter constructed by DeviceAgent with injected ports (journal, provisioner, prune, fill), so that unit tests supply in-memory adapters without a second production adapter myth.
39. As a Device, I want live-current checks for Drop/Queue to use the same current Release + playing Intent notion as today, so that Playlog Drop hover and Queue overlays keep the same refusals.
40. As an agent author, I want ADR-0010 and ADR-0012 respected without a new ADR unless an irreversible trade-off appears, so that architecture review does not re-litigate no-Drop-Event.

## Implementation Decisions

- **Module name:** SequenceCommitter (CONTEXT glossary). Device-local. Distinct from SequenceProvisioner (drafts only) and Catalog maintenance (reason → rebuild/fillup/fill/prune policy).
- **Primary interface:**
  - Drop / Queue end-to-end (validation + trim or `place_in_sequence` + commit spine).
  - `apply_rebuild` / `apply_fillup` — append SequenceProvisioner drafts only; caller already holds the journal.
  - `commit_rebuild_all` / `commit_fillup_all` / `commit_rebuild_unfilled` — open hold, apply drafts for the relevant Intents, prune when today’s code prunes; preserve empty no-op skip and under-lock re-check for unfilled rebuild.
- **Hold discipline:** never nest `hold()`. INTENT_UPSERT and any path already under hold uses `apply_*`. Drop/Queue and all-sequence commits use `commit_*` / Drop / Queue that open hold themselves.
- **Ports:** injected by DeviceAgent — journal `hold` + append, Catalog read, SequenceProvisioner, prune unassigned Files, `request_fill`. Live current for Drop/Queue passed as explicit args or a tiny read port (same observables DeviceAgent uses today).
- **Envelope outside SequenceCommitter:** DeviceAgent (or existing callers) still wraps `defer_auto_sync` and view-notice batch around Drop/Queue and around commit methods that today sit inside those wrappers. SequenceCommitter does not own sync defer or view notices.
- **Catalog maintenance invert:** `MaintenanceActions` / BoundMaintenance bind to SequenceCommitter methods (`commit_rebuild_all`, `commit_fillup_all`, `commit_rebuild_unfilled`, `apply_rebuild` for single-Intent upsert). Fill-after and retire-file policy stay in `after_catalog_change`.
- **DeviceAgent:** thin Drop/Queue facades; delete shallow private `_rebuild_sequence_for_intent` / `_fillup_sequence_for_intent` once unused; upsert path keeps Intent append + maintenance under one hold.
- **Pure helpers:** stay in the Sequence helpers module (`build_sequence`, `fill_sequence`, `place_in_sequence`, `assign_by_budget`).
- **CONTEXT:** add SequenceCommitter; adjust Catalog maintenance, SequenceProvisioner, Drop, and Queue bullets so ceremony ownership is unambiguous.
- **HTTP / CLI:** no new routes; existing Drop/Queue endpoints keep calling DeviceAgent facades.
- **ADR:** preserve ADR-0010 and ADR-0012. No new Event types.

## Testing Decisions

- **Good tests** assert external behavior through SequenceCommitter: given fake ports, Drop/Queue refuse and place correctly; drafts appended under hold; prune / `request_fill` invoked only where the ceremony requires; `apply_*` does not open hold; `commit_rebuild_unfilled` no-ops cleanly when nothing needed. Do not assert DeviceAgent private helper layout.
- **Primary seam:** SequenceCommitter public interface with fake ports (new). Highest seam for ceremony + Drop/Queue product rules.
- **Secondary seam (existing):** Catalog maintenance `after_catalog_change` with actions bound to SequenceCommitter-shaped methods (or fakes of those methods).
- **Tertiary seam (existing, slim):** DeviceAgent / HTTP Drop/Queue tests prove defer/batch wrapping and routing only — not ceremony body.
- **No fourth seam:** do not extract a separate Drop/Queue validator module to test in isolation.
- **Replace-don’t-layer:** retarget maintenance fakes onto SequenceCommitter ports; delete tests that only poke removed agent rebuild privates once module tests are green.
- **Prior art:** `test_sequence_drop`, `test_sequence_queue`, `test_sequence_provision`, `test_catalog_maintenance`; Cache fill module tests with fake ports as the deepen pattern.
- **Gate:** SequenceCommitter coverage for Drop/Queue refusals and fillup commit, apply-vs-commit hold behavior, rebuild-unfilled no-op and re-check, prune/`request_fill` expectations; plus green maintenance policy tests and slim Drop/Queue HTTP/agent routing before merge.

## Out of Scope

- PlaybackDirector / Playback supervision transport deepen (separate plan/spec).
- Moving `defer_auto_sync` or view-notice batching into SequenceCommitter.
- Changing SequenceProvisioner draft math, orphan-mix rules, or Event payload shapes.
- Catalog projection / CatalogJournal spine redesign.
- Peer meet, Cover hydrate, Cache fill policy, CompanionProjection / ViewSnapshotStore.
- New companion UI actions or UI-ACTIONS matrix changes.
- Durable Drop/Queue/pin Events (forbidden by ADR-0010 / ADR-0012).

## Further Notes

- Architecture review top recommendation: collapse Sequence commit ceremony before PlaybackDirector.
- Grilling settled: SequenceCommitter name; Drop/Queue owned by committer; spine-only (not sync/notice envelope); maintenance ports invert; implement Sequence before Playback; separate specs/plans per module.
- Behavior-preserving deepen: companion and multi-device observers should see the same Sequence/Assignment outcomes and the same Drop/Queue error cases as today.
