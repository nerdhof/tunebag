# 16: Shell Album track advance + timeline playhead

**What to build:** Spec US 37 — Album timeline playhead and track advance when Flutter decodes Files. Core `report_shell_release_end` mirrors subprocess `supervise()` album branch (advance track vs finish release). Shell reports album-timeline playhead, reloads next track on natural end, and seek reloads decode when the track file changes.

**Blocked by:** 04 (macOS play loop / shell decode path)

**Status:** resolved

- [x] `finish_shell_release` / `report_shell_release_end` advances mid-album without MarkPlayed
- [x] Shell maps decode position → album timeline via track base offset
- [x] Shell seek uses album timeline + `playablePath` reload when track changes
- [x] Python DeviceCoreApi + Dart controller tests cover multi-track advance and last-track finish

## Answer

`PlaybackSupervisor.finish_shell_release` advances `album_index` + playhead mid-album (Shell reloads decode) or `_continue_after_end` on last track. `PlayablePath.timeline_base_seconds` + Shell `_timelineBaseSeconds` map decode position to Album timeline. Seek reloads when path/base changes. Tests: `test_device_core_api.py` shell album cases; `shell_playback_controller_test.dart` album advance/playhead/seek.

- Integrated on: `integrate/native-client` @ `ea96836` (direct commit; ticket branch N/A)
