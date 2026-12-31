# 03: Shell interactive-ready module

**What to build:** Deepen startup policy out of `main.dart` statement order into one **Shell interactive-ready** module (likely deepen `shell_core_session.dart`). The interface is done when: hub intents/player/playlog are seeded, media handlers are bound, `hub.attach` has completed, and Player has issued `coverPath` for Current so Cover hydrate may have started. `runApp` may precede interactive-ready. Finish half-applied deferrals: coordinator `attach` must **not** call full `cacheSnapshot` on the cold path. Overlap media init with hub seed where independent. Add **Shell interactive-ready** to CONTEXT.md.

**Blocked by:** 02

**Status:** ready-for-agent

- [ ] One module owns interactive-ready sequencing; `main.dart` only calls it
- [ ] Interactive-ready includes hub seed, media bind, hub.attach, Current coverPath issued
- [ ] Coordinator attach cold path does not full-`cacheSnapshot`
- [ ] Media init overlapped with hub seed where independent
- [ ] Flutter tests lock interactive-ready ordering / no attach-time cache walk
- [ ] CONTEXT glossary: Shell interactive-ready

## Comments

- Prefactor pointers: `apps/shell/lib/main.dart`, `view_hub/shell_core_session.dart`, `view_hub/shell_view_hub.dart`, `cache/tunebag_online_coordinator.dart`, `playback/audio_service_media_session_port.dart`, `player/player_controller.dart`.
- Spec: `.scratch/shell-startup-latency/spec.md`.
