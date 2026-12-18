# 01: Core adhoc Intent flag + create + delete-on-switch

**What to build:** `Intent.adhoc`, `artistAdhocIntent` invoke, delete other adhocs when Focus / Play intent moves elsewhere. Python Intent decode parity for Event replay.

**Blocked by:** —

**Status:** ready-for-human

- [x] `Intent.adhoc` on Rust projection + encode/decode/`intent_row`; Python `Intent` + `decode_intent` / `encode_intent` default false
- [x] `artistAdhocIntent` `{ artistId }`: delete other adhocs → create artist-filtered 8h local adhoc → rebuild Sequence, kick fill
- [x] `focusIntent` / `playIntent` / `previousRestore` delete adhocs that are not the new Focus target
- [x] Tests: create, replace, Focus/Play cleanup, Focus-only leaves Current/mode, play with local File (`tests/artist_adhoc_intent.rs`)
- [x] README invoke matrix row

## Acceptance

Shell (or invoke tests) can create one adhoc artist Intent; focusing Explore removes it; a second artist adhoc replaces the first; Play intent on the adhoc with a local File plays.
