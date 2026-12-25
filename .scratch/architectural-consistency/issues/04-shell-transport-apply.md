# 04: Shell transport-apply adapter

**What to build:** Shell applies Device core’s chosen Release through one `_applyTransport` path with a small enum (`stop` / `loadArmed` / `loadUnarmed`) instead of five copies that differ only in null / playing handling and an `armCore` bool. Core reply shape stays one map; no new Device-core verbs. SoftSkipPolicy-style extraction; Shell remains decode-only ([ADR-0013](../../../docs/adr/0013-flutter-shell-packaging.md)).

**Blocked by:** 03 — Takeover Playhead in Device core

**Status:** ready-for-agent

- [ ] One `_applyTransport(reply)` (or equivalent) maps core replies to stop / load-armed / load-unarmed
- [ ] Advance paths (mark played, hard skip, reject-and-continue, natural end, previous, play/resume decode) use it
- [ ] `armCore` bool removed in favor of the enum
- [ ] Shell unit tests cover the adapter via fake core replies; existing playback controller tests stay green
- [ ] No new Device core verbs; reply fields unchanged unless required by 03

## Comments

- Architecture deepen C4. Blocked by 03 so takeover Shell cleanup and this adapter land without two thrashing edits on the same controller.
- Prefactor pointers: `shell_playback_controller` decode/apply copies; `ListenAction`; SoftSkipPolicy as extraction precedent.
