Status: resolved

# ShellViewHub — Flutter Shell observation + beta verb parity

## Problem Statement

The packaged Flutter Shell is the product listener UI (ADR-0013), but everyday use still lags the development companion. Surfaces mostly pull snapshots once, refresh after a tap, or poll Activity on a timer. Peer ingest, Cache fill progress, pairing transitions, and playhead-related section changes therefore do not feel live. Several UI-ACTIONS verbs are missing or thin on Playlog and Player even though Device core already exposes them. Listeners cannot treat the Shell as a usable beta peer of the companion, and authors cannot fix “stale UI” in one place without inventing a second Catalog in Dart or waiting on a Rust core rewrite.

## Solution

Keep Python under the Device core API for this pass. Expose ViewNoticeBus as a host→Dart **section-id invalidation push** on the Device core seam. Add **ShellViewHub**: the in-process Shell subscribe/apply hub that holds last-applied Device-owned section DTOs, a pending overlay for Rate / Reject / Un-reject / Drop, soft vs hard apply strength, Cache section patch, and section subscribe for Flutter surfaces. Surfaces paint from ShellViewHub; they do not fold Events and do not use the UI listener / ViewSnapshotStore / SSE. Then close the UI-ACTIONS matrix for beta in order: Playlog → Player → live Peers/Cache/Activity via the hub. Companion interaction chrome (hover/swipe, fold player, sticky −2) stays later. No new packaging ADR; glossary + UI-ACTIONS document ShellViewHub.

## User Stories

1. As a listener, I want Catalog browse to update when a Peer syncs Ratings and tags, so that I do not need a manual refresh to see shared Catalog changes.
2. As a listener, I want Playlog to update when Assignments or Last heard change on this Device or via Peer, so that past / current / upcoming stay honest while I listen.
3. As a listener, I want Intents and Shared sequences to update after fillup or rebuild without leaving the tab, so that Drop / Queue / Regenerate outcomes appear live.
4. As a listener, I want Peers and pairing session chrome to update from Device notices, so that dual-confirm and Sync do not depend on leaving and re-entering the tab.
5. As a listener, I want Cache status and fill progress to update live, so that Metered / Fill now / Fill all feel observable on the phone.
6. As a listener, I want Activity notes to arrive without an 8-second poll, so that local agent work is visible promptly.
7. As a listener, I want Player metadata (title, annotate, transport flags) to refresh from section applies, so that OS and in-app Player stay aligned with Catalog.
8. As a listener, I want the seekbar to keep ticking locally between notices, so that smooth playback UI does not depend on Catalog remount storms.
9. As a listener, I want Rating a Release on Playlog to show immediate pending star chrome, so that annotate feels responsive.
10. As a listener, I want Reject confirm-click pending chrome on Playlog / Catalog / Player to clear when the section’s hard apply lands, so that Soft/Hard visibility follows ADR-0007 snapshots.
11. As a listener, I want Un-reject pending chrome to use the same overlay model, so that recovery matches other annotate verbs.
12. As a listener, I want Drop from sequence pending greying on Playlog upcoming, so that Drop feedback matches companion semantics without a private Set per page.
13. As a listener, I want a failed Rate / Reject / Un-reject / Drop invoke to drop that pending entry and show an error, so that the UI does not stick in a fake committed state.
14. As a listener editing tags, I want a soft notice not to remount the focused editor, so that Peer updates do not steal focus mid-edit.
15. As a listener who just mutated, I want hard apply to full-replace the affected section and clear that section’s pending, so that committed Catalog values win.
16. As a listener Rate-ing while a Peer applies another annotate, I want soft apply with focus to stay pendingOnly, so that my in-progress Tag draft survives until I commit.
17. As a listener watching origin fill, I want Cache progress to patch the last-applied Cache DTO without clearing annotate pending, so that progress and pending do not fight.
18. As a listener, I want Playlog download / Cache cells to reflect patched Cache state, so that fill progress is visible on the daily surface.
19. As a listener, I want Soft Rejected rows visible (muted) and Hard Rejected gated by the Rejected filter on Catalog, so that Reject product rules match the companion.
20. As a listener on Playlog, I want Soft/Hard Reject visibility in-window per UI-ACTIONS, so that Rejected Releases are not mysteriously missing or over-shown.
21. As a listener on Playlog, I want the annotate kit (Rate / Tag / Reject / Un-reject), so that I can curate without switching to Catalog.
22. As a listener on Playlog, I want Drop from sequence on upcoming Releases, so that I can reshape the queue without Reject or Skip.
23. As a listener on Playlog, I want Queued Intent select and Play now, so that I can switch Intent playback from the daily surface.
24. As a listener on Playlog, I want cover / row Play / Pause for playable rows, so that transport from the list stays available.
25. As a listener on Player, I want Mark played, Stop, and Seek wired to Device core, so that signal rules match the companion Player job.
26. As a listener on Player, I want annotate kit parity where the surface job requires it, so that now-playing curation matches UI-ACTIONS.
27. As a listener on Catalog, I want Queue front/back and annotate to keep working while painting from ShellViewHub, so that existing ticket-09 verbs stay live after the hub cutover.
28. As a listener on Intents, I want Switch to intent, Fill now / Fill all, Drop, and hours/CRUD to keep working via the hub, so that plan management stays beta-complete.
29. As a listener on Cache, I want Metered toggle and Fill all to remain, with live snapshot/patch via the hub, so that metered packing is usable.
30. As a listener on Peers, I want pair / confirm / unpair / Sync to remain, with live peers and pairing_session sections, so that trust setup works on the phone screen.
31. As a listener, I want session UI toggles (Catalog Rejected filter, name filters, Intent expand) to stay outside ShellViewHub, so that view state is not confused with Catalog snapshots.
32. As a listener, I do not want the Shell to use the UI listener or SSE, so that product packaging stays on Device core API (ADR-0013).
33. As a listener, I do not want Flutter to re-fold the Event log into a second Catalog, so that CatalogJournal remains the only projection.
34. As a listener, I do not want section pushes to carry full Catalog payloads, so that Device invalidation stays section-id coalescing plus snapshot pull.
35. As a developer, I want ViewNoticeBus to remain the single Device invalidation spine, so that Shell and companion do not grow parallel mark APIs.
36. As a developer, I want Device core to push coalesced section ids for `mixes`, `playlog`, `intents`, `peers`, `cache`, `activity`, `pairing_session`, and `player`, so that ShellViewHub can refetch only what changed.
37. As a developer, I want successful Shell mutations to request hard intake for affected sections locally, so that user actions do not wait solely on a soft bus echo.
38. As a developer, I want ShellViewHub pending keys shaped like `(section, entityId, verb)`, so that Rate and Reject on the same Release do not clobber each other.
39. As a developer, I want pending cleared when that section’s confirmed snapshot is hard-applied (and soft apply rules match companion clear-on-apply for that section), so that reconcile stays simple for beta.
40. As a developer, I want fetch coalescing for overlapping section refetches owned by ShellViewHub or its adapter, so that pages do not each invent timers.
41. As a developer, I want Activity’s periodic poll removed once notice push works, so that one freshness model remains.
42. As a developer, I want CONTEXT.md to define ShellViewHub and keep ViewSnapshotStore companion-only, so that agents do not port SSE into the Shell.
43. As a developer, I want docs/UI-ACTIONS.md to state that the Shell mirrors verb semantics via Device core + ShellViewHub, so that reactivity docs match packaging.
44. As a developer, I want no new ADR for ShellViewHub, so that ADR-0013 remains the packaging decision and this module is glossary-level.
45. As a developer, I want Flutter Device core call sites stable for a later Rust backend, so that ShellViewHub does not depend on Python types.
46. As a developer, I want companion ViewSnapshotStore left as the browser hub, so that `tunebag serve` keeps working for development.
47. As a developer, I want beta to defer companion chrome (hover halves, swipe confirm chips, player fold, sticky −2), so that verb + live freshness ship first.
48. As a developer, I want Playlog verb close before Player polish and before Peers/Cache/Activity live cutover, so that the daily surface is fixed first.
49. As a developer, I want tests at the Device core / shell-host bridge for section-id push, so that native EventChannel wiring cannot silently drop notices.
50. As a developer, I want ShellViewHub unit tests against a fake Device core client, so that soft/hard/pending/patch regressions are cheap without a device.
51. As a listener on a restricted SKU, I want observation and verbs to keep working with `origin_fetch` off, so that Peer fill and Catalog sync remain the packing path.
52. As a listener, I want Sync to remain Event-log exchange, not a fake “reload UI” button, so that freshness stays on notices + ShellViewHub.
53. As a listener, I want PLAYHEAD heartbeats not to storm full Playlog remounts, so that position ticks stay Shell-local and section applies stay intentional.
54. As an agent author, I want one Shell cutover to hub-driven paint per surface touched, so that pull-only and hub paths do not coexist long-term on those surfaces.
55. As an agent author, I want Rust tunebag-core write/notice port out of this spec, so that beta UI is not blocked on a language rewrite.

## Implementation Decisions

- **Product bar:** usable beta = live section freshness + UI-ACTIONS product verbs. Companion layout/gesture chrome deferred.
- **Backend for this pass:** Python DeviceAgent under Device core API / shell host. No requirement to finish tunebag-core Rust writes.
- **Module name:** ShellViewHub (CONTEXT glossary). Shell-local; not Catalog projection; not ViewSnapshotStore; not UI listener.
- **Device invalidation:** ViewNoticeBus remains the spine. Device core exposes host→Dart push of coalesced section ids only (same section set as companion notices). No parallel mark API. No pushed Catalog Event payloads.
- **Confirmed state:** last-applied Device core section DTOs from existing snapshot invokes (`mixes` / playlog / intents / peers / cache / activity / pairing_session / player and related).
- **Pull after push:** ShellViewHub refetches affected snapshot methods when section ids arrive; surfaces subscribe to hub view updates, not to raw channel noise.
- **Apply strength:** `soft` = bus-driven notice path; `hard` = successful user mutation path. Soft + focused editor → pendingOnly / no full remount. Hard → full section replace and clear that section’s pending.
- **Pending overlay:** Rate, Reject, Un-reject, Drop only for beta. Keys `(section, entityId, verb)`. On invoke failure, drop pending and surface an error. Play/Pause may stay transport-local.
- **Cache patch:** ShellViewHub supports patching last-applied Cache DTO for throttled origin progress without clearing pending; full replace remains for start/end and structural Cache changes.
- **Player split:** seekbar / decode ticks stay Shell-local; Player section metadata comes from snapshot applies.
- **Session chrome outside hub:** Catalog Rejected filter, name filters, Intent expand/collapse, player fold CSS — outside ShellViewHub.
- **Verb close order:** (1) Playlog annotate, Drop, Queued Intent + Play now, Soft/Hard visibility; (2) Player Mark played / Stop / Seek / annotate gaps; (3) retarget Peers / Cache / Activity to live hub (verbs largely exist).
- **Docs:** add ShellViewHub to CONTEXT; cross-link UI-ACTIONS for Shell reactivity. No new ADR (ADR-0013 already forbids Shell-over-HTTP/SSE and companion ViewSnapshotStore as product path).
- **Platform wiring:** MethodChannel (or equivalent) remains for invokes; add EventChannel or host→Dart callback for section-id push on packaged hosts that already embed Device core.
- **Fake client:** Device core fake gains notice subscription + snapshot hooks so ShellViewHub and controllers test without native embed.

## Testing Decisions

- **Good tests** assert external behavior at the fewest seams: given section invalidations and mutate/snapshot results, observers see the right merged state, pending lifecycle, and soft/hard/patch rules. Do not assert Flutter widget trees, Python private helpers, or EventChannel implementation details as acceptance.
- **Primary seam — Device core API / shell-host bridge:** section-id push sourced from ViewNoticeBus; existing snapshot and mutate invokes still return Device-owned DTOs / outcomes. Prior art: Device core API tests, shell-host bridge / catalog-intents tests, ViewNoticeBus / ui-view-notices tests.
- **Secondary seam — ShellViewHub:** fake Device core client drives soft/hard/pending/patch and section subscribe. Prior art: companion ViewSnapshotStore facade contracts (semantics only, not JS port); Dart `device_core_fake` and controller tests.
- **Not seams for this work:** CatalogJournal/projection internals; companion HTTP/SSE; tunebag-core Rust parity; full widget e2e as the merge gate.
- **Cutover gate:** bridge tests prove notices cross FFI; ShellViewHub tests prove apply rules; Playlog verb tests (controller or core-client level) prove matrix close for the Playlog slice before calling beta Playlog done.

## Out of Scope

- Implementing tunebag-core Rust write path, notice push in Rust, or dropping CPython embed.
- Shell-over-HTTP, Shell-over-SSE, or packaging companion ViewSnapshotStore inside Flutter.
- Re-folding Catalog Events in Dart.
- Full companion chrome parity (cover hover Queue halves, swipe confirm chips, player soft-fold, Playlog sticky −2 home, icon density).
- Changing Event merge rules, Soft Reject window, Sequence fillup vs rebuild, Drop/Queue product rules, or Peer mTLS design.
- Retiring `tunebag serve` / companion as a development tool.
- iOS App Store ship or restricted-store submission work beyond respecting `origin_fetch`.
- USB file transport, cross-network relay, Foobar/Vanilla adapters.

## Further Notes

- Grill settlements: beta bar (A); Device-owned DTOs; name **ShellViewHub**; push section ids then pull; soft/hard; pending for four annotate/Drop verbs; Cache patch; soft+focus pendingOnly; Playlog→Player→live other surfaces; seekbar Shell-local; docs via CONTEXT + UI-ACTIONS, no new ADR.
- ViewSnapshotStore remains the companion browser hub; ShellViewHub is the parallel *role* for the Shell on Device core API — shared vocabulary for sections/pending/soft/hard, not shared code.
- Tracker: `.scratch/shell-view-hub/` (this spec). Issues 01–06 **resolved** (implementation). Spec is `ready-for-human` for install/dogfood acceptance of the beta bar.
- **Next product focus** after this beta: `.scratch/shell-dogfood/` (daily-driver reliability → multi-device pack → targeted density)—not visual polish or a design epic.
- Dual SKU: observation and verbs must work with `origin_fetch` off; do not “fix” empty Cache by re-enabling origin.

## Answer

ShellViewHub + section notices shipped; dogfood acceptance closed out for this epic.
