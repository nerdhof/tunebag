# 05: Previous-restore from Playlog past

**What to build:** Previous on a Playlog past row clears sticky Played or Skipped on that Release, places it at Sequence[0] of the row’s source Intent, **Focus intent** that Intent, sets mesh Current to that Release, mode `playing` on the authoring Device (peer yield).

**Blocked by:** 04 — Advance — Mark played / natural end / Skip

**Status:** resolved

- [x] Past entries expose source Intent id from advance time
- [x] Previous-restore verb: un-Play or un-Skip, Sequence[0] place + fillup, Focus, Current, play + yield
- [x] Shell ◀ / Previous on past rows calls restore (not cushion-only replay at old playhead alone)
- [x] Synced Peer sees Focus + Current + Sequence head after restore
- [x] Automated tests for Played and Skipped restore paths

## Acceptance

Mark played (or Skip) a Release, then Previous on its past row → that Release is Focused Intent’s Sequence[0] and Current, playing on this Device; sticky Played/Skipped cleared so it is eligible again; peer Playlog matches after sync.

## Comments

- **2026-12-16:** Resolved. New Event `past_cleared {mix_id}` (Rust + Python floor, no Catalog shape change so `PROJECTION_VERSION` stays 4): Played / Skipped / `past_cleared` are now last-by-author-time per Release and flag via `merge_wins` keys `played|<mix>` / `skipped|<mix>` (a clear beats older Played/Skipped, a later Played/Skipped sticks again, apply order never matters; `apply_mix_added` no longer revives a cleared flag from the old Mix row). Notices: Mixes + Playlog + Activity; Activity text `Restored — <mix>`. Verb `previousRestore {mixId}` -> `{mixId, intentId, playing, positionSeconds}`: validates first (known, not Rejected, in past = Played/Skipped or the live ◀ cushion, local File, an Intent to return to), then one Peer nudge for: playhead of the Release being left (if this Device was decoding it), `past_cleared`, Playhead 0, Sequence[0] of the **source Intent** (`past_source_intents`; else Focused; else any Intent whose filter takes it) with fillup, `focused_intent_set` if that Intent was not Focused, Current + mode `playing` (restarts at 0:00), peer yield (fail-open). Other Intents' Sequences are untouched. `pull_to_front` / prune now keep the Release being made Current (zero-hours Intent no longer risks pruning its File). Playlog offset 0 / `current_mix_id` now prefer the **mesh Current** (this Device's armed transport only stands in when the Catalog has none), which closes ticket 04's peer gap: a synced Peer shows Focus + Current at 0 + the Sequence head. Side effect: Stop keeps Current, so offset 0 stays after Stop (test renamed `stop_rewinds_to_zero_and_keeps_current_without_marking_played`; matches ADR-0017 / ticket 03). Shell: `PlaybackCoreClient.previousRestore`, Playlog past-row ◀ and media Previous call it (decode what core chose, `armCore: false`), no more cushion-only `playMix(timelineSeconds: 0)`. Tests: `previous_restore.rs` (Played + Skipped paths, re-Play / re-Skip after restore, source Intent != Focus, legacy row without `intent_id`, refusals write nothing, synced Peer, notices, playablePath), `peer_yield.rs` (restore yields a playing Peer), Python projection (order independence), Dart controller tests. Known gaps: (1) restore refuses a past row without a local File (the Shell only offers ◀ on playable rows; Played maintenance deletes the File once a replacement is local and the cushion is 5 min) - a stopped-on-head + fill fallback like Play intent is possible later; (2) a Played/Skipped Release that fillup redraws into the Focused Sequence tail is shown as upcoming, not past (existing ticket 04 `included` rule); (3) `tests/test_tunebag_core_events.py` has 4 Rust/Python parity failures at the base (`past_source_intents` / `author_seq` missing from the Python snapshot, ticket 04) - unchanged; (4) `playlog_scroll_test` 2 Shell failures pre-existing; (5) Python escape hatch has the Event + projection floor only, no restore verb.
