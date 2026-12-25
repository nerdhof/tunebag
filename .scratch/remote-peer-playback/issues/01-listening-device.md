# 01: Project listening Device from mode author

**What to build:** On `ListeningModeSet` apply, when merge wins, store `listening_device_id = event.device_id()`. Expose `listening_device_id` + `listening_device_name` on `playerState` and `playlog`.

**Blocked by:** —

**Status:** resolved

- [x] `CatalogState.listening_device_id` set from winning `listening_mode_set` author (including `stopped`)
- [x] `playerState` / `playlog` include `listening_device_id` and resolved Device `name`
- [x] Tests: play/pause/stop update author; snapshot round-trip preserves the field

## Acceptance

After Device A plays, a synced peer’s `playerState` reports A’s id and display name as the listening Device while mode is `playing`.
