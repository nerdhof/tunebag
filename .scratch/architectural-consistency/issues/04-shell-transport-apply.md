# 04: Shell transport-apply adapter

**What to build:** Shell applies Device core’s chosen Release through one `_applyTransport` path with a small enum (`stop` / `loadArmed` / `loadUnarmed`) instead of five copies that differ only in null / playing handling and an `armCore` bool. Core reply shape stays one map; no new Device-core verbs. SoftSkipPolicy-style extraction; Shell remains decode-only ([ADR-0013](../../../docs/adr/0013-flutter-shell-packaging.md)).

**Blocked by:** 03 — Takeover Playhead in Device core

**Status:** resolved

- [x] One `_applyTransport(reply)` (or equivalent) maps core replies to stop / load-armed / load-unarmed
- [x] Advance paths (mark played, hard skip, reject-and-continue, natural end, previous, play/resume decode) use it
- [x] `armCore` bool removed in favor of the enum
- [x] Shell unit tests cover the adapter via fake core replies; existing playback controller tests stay green
- [x] No new Device core verbs; reply fields unchanged unless required by 03

## Comments

- Architecture deepen C4. Blocked by 03 so takeover Shell cleanup and this adapter land without two thrashing edits on the same controller.
- Prefactor pointers: `shell_playback_controller` decode/apply copies; `ListenAction`; SoftSkipPolicy as extraction precedent.

## Answer

- `apps/shell/lib/playback/transport.dart`: `TransportApply { stop, loadArmed, loadUnarmed }` and `Transport`, which reads each core reply shape (verb map, `AdvanceReply`, `reportReleaseEnd`).
- `ShellPlaybackController._applyTransport` replaces `_decodeWhatCoreChose`, `_applyAdvance`, the natural-end branch and the `armCore` bool. `playMix`, seek reload, OS ▶ and inbound remote play go through it too.
- No Device core change; reply fields unchanged.

One `stop` for every path changes two natural-end behaviours (both tested, both failed before):

- Natural end onto a next Release that is not local now keeps the new mesh Current id (was: the finished one).
- Pause after a stopped natural end no longer calls `reportReleaseEnd` a second time.

Also: advance stops now call decode `stop` themselves (callers had already stopped), and inbound remote play adopts the Intent core reports.

**Seen, not changed:**

- An armed load whose File is not playable leaves core `playing` with no audio (unarmed loads pause core).
- A `stop` reply does not cancel a load already in flight.
- `playIntent` / `previousRestore` do not silence the outgoing source before loading, so its ticks can be reported against the new Current.

**Already failing on the base branch:** Shell `test/review_fix_test.dart` (intent sequences for expanded intents).
