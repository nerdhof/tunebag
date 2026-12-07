# 04: Playlog live + UI-ACTIONS verb close

**What to build:** Playlog becomes the beta daily surface: paints from **ShellViewHub** (live on section notices), with annotate kit, Drop on upcoming, Queued Intent + Play now, and Soft/Hard Rejected visibility per UI-ACTIONS. Manual refresh-only / stale Playlog is gone for this surface. Companion hover/swipe chrome deferred.

**Blocked by:** 03 (ShellViewHub facade + fake core)

**Status:** resolved

- [x] Playlog updates from hub soft/hard applies (no reliance on manual refresh for Peer/local Catalog changes)
- [x] Rate / Tag / Reject (confirm) / Un-reject on Playlog rows
- [x] Drop from sequence on upcoming (with pending greying via hub)
- [x] Queued Intent select + Play now
- [x] Soft/Hard Rejected visibility rules honored on Playlog in-window rows
- [x] Controller/hub-level tests (or core-client fakes) cover the verb + refresh path; widget e2e not required as merge gate

## Answer

**Shipped.** Playlog paints only from **ShellViewHub**; the Refresh button and per-screen fetch are gone. `PlaylogController` (now a `ChangeNotifier`, `apps/shell/lib/playlog/playlog_controller.dart`) resolves the Queued Intent, sets `hub.playbackIntentId`, subscribes to the hub's `playlog` events and exposes `rows` = hub-confirmed rows merged with the hub pending overlay. A `playlog` notice (Peer ingest, local Catalog change, Assignment / Last heard change, fillup) soft-applies and repaints with no tap. An `intents` notice reloads the Queued Intent list (a removed Intent falls back to the first one).

**Verbs (all through the hub).**
- Rate / Reject / Un-reject: `hub.runPending` with `(playlog, mixId, verb)`; chrome (stars, Soft-muted row) comes from the pending overlay, cleared by the hard apply of `playlog` + `mixes`. Failure drops that entry and sets `controller.lastError` (screen shows a SnackBar). Tag: `hub.runMutation` (no pending, per spec), hard `playlog` + `mixes`. The annotate kit (`shared/annotate_kit.dart`, Reject = confirm-click) is now on every Playlog row.
- Drop from sequence: upcoming rows only (`offset > 0`, never past or live current); confirm-click ⊖ → 💥; `runPending(drop)` greys the row until the hard apply of `playlog` + `intents`.
- Queued Intent select (browse; does **not** switch playback) + Play now (`playNow`: selects that Intent in `ShellPlaybackController`, then pauses if the Playlog snapshot says it is playing, else `resumeOrPlayCurrent`). Row Play / Pause / Play-previous remain and hard-refresh via the hub.
- Soft / Hard visibility (`PlaylogRowView.rejectKind` / `statusGlyph` / `showSize`): `✕` + size for Soft (<5 min), `✕` no size for Hard, normal Cache glyphs otherwise; Rejected rows are not playable. **Decision:** Dart decides Soft vs Hard from `rejected_at` + clock (the Device `soft_rejected` flag goes stale between pulls, since no notice fires at the 5-minute boundary); the flag is used only when `rejected_at` is missing. Hard-Rejected rows stay shown only while the Device still returns them (Device already omits Hard from Past).

**App-level hub wiring (05/06 consume, do not recreate).** `main.dart` builds one `ShellViewHub(core)` and a `ShellCoreSession(core, hub)` (`lib/view_hub/shell_core_session.dart`): `session.start` = `core.start` then `hub.attach()`; `session.restart` = stop, start, re-`attach()`; `session.stop` = `hub.detach()` then `core.stop` (the host ends the subscription on stop). `TunebagShellApp` takes `hub` and wraps `MaterialApp` in `ShellViewHubScope` (`lib/view_hub/shell_view_hub_scope.dart`); surfaces call `ShellViewHubScope.of(context)` (or take the hub via constructor, as Playlog does through its controller). Surfaces never construct or attach a hub.

**Fake core.** `FakeDeviceCoreClient` gained `mutationCalls`, `mutationHooks` (gate or fail Rate / Reject / Un-reject / Tag / Drop), `playableResult`, `beginTransportMixIds`, `pauseCalls`.

**Not done / left.** No companion hover/swipe chrome (Drop is a visible ⊖ button). Playlog download cells do not yet patch from Cache progress (Python marks `playlog` on download start/end, which is enough here; Cache patch painting belongs with ticket 06). The Player bar, Catalog, Intents, Cache, Peers and Activity pages still use their own pull/poll (tickets 05/06). `PlaylogController.start()` is a no-op on a second call; the controller is not disposed at app quit.

**Verification.** `flutter test` (all 96 pass: 26 new `playlog_controller_test.dart` cases covering live soft repaint, pending lifecycle per verb, failure drop + error, Soft/Hard rules, Drop guard, Intent select, Play now / pause, row transport; 4 new `shell_core_session_test.dart` cases covering attach after start, re-attach on restart, detach on stop, scope lookup). `flutter analyze` clean on touched files.


Branch: `ticket/shell-view-hub-04-playlog-live-verbs` · code tip `9580001` (based on `integrate/shell-view-hub` @ `3aec55d`, already up to date) · worktree `/Users/wabu/pro/tunebag-wt-svh-04` · hub attached in `apps/shell/lib/main.dart` via `ShellCoreSession`.
