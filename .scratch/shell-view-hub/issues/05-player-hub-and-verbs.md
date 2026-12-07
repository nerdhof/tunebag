# 05: Player section via hub + Mark played / Stop / Seek / annotate gaps

**What to build:** Player metadata and annotate chrome follow **ShellViewHub** section applies; seekbar ticks stay Shell-local between notices. Wire missing Player verbs (Mark played, Stop, Seek, annotate gaps) through existing Device core so the Player job matches UI-ACTIONS for beta.

**Blocked by:** 03 (ShellViewHub facade + fake core)

**Status:** resolved

- [x] Player section metadata refreshes from hub applies (title / transport flags / annotate state as applicable)
- [x] Seekbar continues local ticks without Catalog remount storms
- [x] Mark played, Stop, and Seek invoke Device core with product signal rules
- [x] Annotate kit gaps on Player closed where UI-ACTIONS requires them
- [x] Tests at Device core client / hub seam for the new Player verb paths

## Answer

**Shipped.** Player cutover to ShellViewHub plus the missing Player verbs.

- `player/player_controller.dart` (new): `PlayerController` paints from the hub `player` section (title / artist / playing / position / annotate fields), loads the cover only when `current_mix_id` changes, and has no poll (the 1 s `_poll` in `PlayerBar` is gone). Rate / Reject use `hub.runPending` (pending stars / rejected echo, cleared by the hard apply, dropped + `lastError` on failure); Tag, Play/Pause, Skip, Stop, Mark played and Seek use `hub.runMutation` and hard-refresh the sections they touch (annotate → player+mixes+playlog; Mark played → player+playlog+intents+mixes; Stop/Skip → player+playlog; Seek → player).
- `player/player_seekbar.dart` (new) + `ShellPlaybackController.timelinePositions`: seekbar ticks come from the decode position stream (album-timeline seconds), never through core or hub. Hub applies only resync via `reconcileSeekPosition` (local wins while playing unless it drifted >3 s).
- `PlayerBar` now takes optional `hub`; Mark played button, seekbar, `Un-reject` removed on Player (`AnnotateKit(allowUnreject: false)`, UI-ACTIONS matrix says Player is Reject-only; default stays true for Playlog / Catalog).
- **Mark played product rule (Python change, needed):** the bridge `markPlayed` used plain `agent.mark_played` (no Last heard, no advance). Now `markPlayed` with no `mixId` (or the live current) = `mark_played_and_continue` (Last heard + Played, playhead reset to 0, next local Release, not Skip), matching the companion `/api/player/mark-played`; another `mixId` still only marks. `DeviceCoreApi` gained `mark_played_and_continue` / `current_mix_id`; `Agent.mark_played_and_continue` now uses `begin_shell_transport` when Shell owns decode (previously `play()` would flip `_shell_playback` off and spawn a local player). Dart `markPlayed()` signature is unchanged (no fake churn); `ShellPlaybackController.markPlayed()` loads the returned next mix, or idles if the core stayed on the current one. Stop already was core idle-at-0 (`agent.stop`); Dart now also resets its local position and does not rewrite the playhead after.
- Tests: `test/player_hub_verbs_test.dart` (19, fake Device core + real hub + playback controller: section-applies, no poll, local ticks don't pull anything, Mark played / Stop / Seek core calls and refreshes, pending lifecycle, failure, Un-reject gap); Python `tests/test_device_core_api.py::test_mark_played_and_continue_stays_shell_playback`, `tests/test_device_shell_host.py::test_bridge_player_verbs_mark_played_stop_seek`. Full `flutter test` green (87); Python shell-host / core-api / docs / player-push tests green.

**Temporary assumption (hub scope).** Ticket 04 owns constructing + `attach()`-ing the hub and exposing it to the tree; `main.dart` is untouched here. `PlayerBar(hub: ...)` consumes an injected hub; with `hub == null` it builds and attaches its own (`ownsHub`) so the branch runs standalone. When 04 lands, pass `hub: widget.hub` in `main.dart` and the stand-in disappears. Until then Player has its own hub next to any other (double pulls only).

**Not done / left.** Player uses `hub.playbackIntentId == null` (Device default intent resolution); 04 should set it when it owns intent selection. Seek while stopped reloads and plays (existing `ShellPlaybackController.seek` behavior, unchanged). Track-title / album-index chrome not added. No widget test of `PlayerBar` itself (controller/seekbar-logic level only). Untracked generated platform files from `flutter pub get` in the worktree were not committed.
