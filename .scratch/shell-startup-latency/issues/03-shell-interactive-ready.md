# 03: Shell interactive-ready module

**What to build:** Deepen startup policy out of `main.dart` statement order into one **Shell interactive-ready** module (likely deepen `shell_core_session.dart`). The interface is done when: hub intents/player/playlog are seeded, media handlers are bound, `hub.attach` has completed, and Player has issued `coverPath` for Current so Cover hydrate may have started. `runApp` may precede interactive-ready. Finish half-applied deferrals: coordinator `attach` must **not** call full `cacheSnapshot` on the cold path. Overlap media init with hub seed where independent. Add **Shell interactive-ready** to CONTEXT.md.

**Blocked by:** 02

**Status:** resolved

- [ ] One module owns interactive-ready sequencing; `main.dart` only calls it
- [ ] Interactive-ready includes hub seed, media bind, hub.attach, Current coverPath issued
- [ ] Coordinator attach cold path does not full-`cacheSnapshot`
- [ ] Media init overlapped with hub seed where independent
- [ ] Flutter tests lock interactive-ready ordering / no attach-time cache walk
- [ ] CONTEXT glossary: Shell interactive-ready

## Comments

- Prefactor pointers: `apps/shell/lib/main.dart`, `view_hub/shell_core_session.dart`, `view_hub/shell_view_hub.dart`, `cache/tunebag_online_coordinator.dart`, `playback/audio_service_media_session_port.dart`, `player/player_controller.dart`.
- Spec: `.scratch/shell-startup-latency/spec.md`.

## Answer

_Draft: ticket stays `claimed` until the merger resolves it._

`ShellCoreSession.startInteractive` (`view_hub/shell_core_session.dart`) owns cold start; `main.dart` calls it once and passes `mount` (`runApp` + end of first frame). Order:

1. Media port creation starts, in parallel with `core.start` and library prefs.
2. Media handler bind ∥ hub seed (intents, player, playlog, Focus adopt). Binding waits for `core.start` so a media key cannot reach a stopped core.
3. Coordinator attach, then `mount`, so OS metered is pushed before the fill request (same order as before).
4. `hub.attach`, `coverPath` for Current (issued, not awaited), `requestFill`.

`TunebagOnlineCoordinator.attach` no longer calls `cacheSnapshot`. Linux/Windows audio handler init moved from `main` into `productionMediaSessionPort`. Glossary term added to `CONTEXT.md`.

### Behavior to know about

- **Android fill notification is blank on cold start.** Soft Cache pulls stay deferred until the Cache or Catalog tab opens, so the peer-online notification reads "peers online" during a fill until then (or until a Sync, which still pulls `cacheSnapshot` when it finishes). A light fill status is C4 / ticket `05`.
- **Current `coverPath` is requested twice.** The module issues it, and `PlayerController` also does on mount. Core does not dedupe cover ensure (`cover_hydrate.rs` spawns a thread per miss), so a missing Current cover can be fetched twice. `PlayerController` already re-requests on each Player apply while the cover is missing.

### Verification

- New `test/shell_interactive_ready_test.dart` (ordering, overlap, no Cache walk); coordinator tests updated.
- Full `flutter test` after merging `integrate` at `e192d36`: 10 failures, the same test names as with this change stashed at `45800f0` (pending-overlay tests in Catalog, Intents, Player, Playlog).
- Not run: device or desktop launch. No timing measured, so the effect on the ~2 s gap from ticket `01` is unknown.
