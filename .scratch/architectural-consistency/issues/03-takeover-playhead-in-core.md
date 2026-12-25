# 03: Takeover Playhead in Device core

**What to build:** Becoming audible on an existing mesh Current (Resume listening and other takeover arms) takes the live Peer Playhead inside Device core: sync yield + position **outside** the Journal lock, then arm transport (fallback to Event-log Playhead). Shell stops fetching Peer playhead and patching via `reportPlayhead` after arm. Record [ADR-0019](../../../docs/adr/0019-takeover-playhead-in-core.md) (reopens remote-peer-playback’s Shell-side fetch; cites ADR-0011 / ADR-0013). Link the ADR from CONTEXT Resume listening / Playback bullets if wording must change.

**Blocked by:** None (can start immediately; Listening track)

**Status:** resolved

- [x] One core path arms from live Peer Playhead on takeover (Journal unlocked for the Peer call)
- [x] Shell no longer runs Peer-playhead-for-takeover or post-arm playhead patch (incl. armed load paths)
- [x] Core tests lock resume / takeover from live Peer position; yield ordering preserved
- [x] ADR-0019 landed and linked from CONTEXT where Resume listening / Playback wording needs it
- [x] Product refusals for paused-resume age-gate / not-local File stay as today

## Comments

- Architecture deepen C3. Unblocks 04 (same Shell surface — avoid fighting it twice).
- Prefactor pointers: Shell `_peerPlayheadForTakeover` / `resumeListening` patch; core `resume_listening`, `arm_transport`, Peer yield; Journal→Playback lock order comment on `with_locked_listen`.
- remote-peer-playback deliberately chose Shell fetch; this ticket reopens that with an ADR.
- Code review (2026-12-25), deferred: a decode load failure on a `loadUnarmed` path (play Release, OS ▶, cross-file seek) happens after arm, so mesh Current has moved and a listening Peer has been yielded before core is paused. On `main` these paths loaded before `beginTransport`. Not surgical to restore: (a) loading into the live player before arm replaces the outgoing source early and needs new handling for completed-during-reload, a second seek to the armed position and an album track change; (b) a throwaway-player probe adds a `DecodePort` method and a second platform player that needs a macOS / Android smoke. `loadArmed` verbs armed before decode on `main` too. Revisit if dogfood hits it; (b) is the smaller candidate.

## Answer

Core `8c805a8`, Shell `99afb5d`, merge of `integrate/architectural-consistency` `abcfc92`.

- `takeover.rs`: verb refusals under the lock, then Peer `/api/player/playhead` (+ synchronous `yield` when audible) with no lock held, then arm and append `PLAYHEAD`. Covers `resumeListening`, `beginTransport`, `playIntent`, inbound `peerPlay` (600 ms per RPC there, so the caller does not time out).
- `beginTransport` replies `{mixId, intentId, playing, positionSeconds}` and takes optional `positionSeconds` (seek / restart; beats takeover) and `holdPlayhead` (OS ▶ resumes the stored Playhead at any age, as before).
- Shell arms before loading decode. A decode load failure now happens after arm: core is paused, and the Peer has already yielded.

**Known limit:** the Peer answers with its last *reported* position. The Shell reports at most every 15 min while playing (plus pause / seek / end), so taking over from a Peer that has played uninterrupted can still resume up to ~15 min behind. Extrapolation / non-durable decode ticks were out of scope.

**Already failing on the base branch:** `tests/annotate_notices.rs` (`mixRate` also notifies `player`) and Shell `test/review_fix_test.dart` (intent sequences for expanded intents).

