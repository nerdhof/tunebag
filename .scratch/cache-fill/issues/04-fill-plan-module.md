# 04: Fill plan module

**What to build:** Cache fill chooses what to fetch next through one pure Fill plan module (urgency order, actionable gating, a single origin decision). The fill pass still runs on Cache fill but only executes the planner’s actions (probe / fetch by Peer or origin lane / peer nudge) so Metered, Fill now / Fill all, and preferred-origin behavior stay the same and can be locked at the planner interface without standing up the full pass.

**Blocked by:** remote-peer-playback 04 — Resume listening verb (peer + local)

**Status:** resolved

- [x] Pure planner owns urgency, actionable, and one origin decision used by both schedule and recheck paths
- [x] Cache fill pass executes planner actions; product fill behavior unchanged for Metered / overrides / preferred-origin
- [x] Fill policy unit tests can target the planner (replace don’t layer on the three origin-gate call sites)
- [x] Peer File HTTP routes and Cover hydrate still live on Cache fill for this ticket (moved in 05 / 06)

## Comments

- Architecture deepen candidate 2a. Work order: after resume-listening; then 05 / 06.
- Resolved in `2bdcb44` (`crates/tunebag-core/src/fill_plan.rs`). `cargo test -p tunebag-core`: 425 passed.
- The planner plans probe / fetch (lane + origin allowed) / peer nudge. Announce and progress stay plain side effects of the pass.
- **Preferred-origin (product call 2026-12-25: B):** preferred-peer wait holds back an origin-only fetch, but not the origin fallback after a failed Peer copy. Differs from removed Python `cache_fill.py` (which held back both). Locked by `origin_fallback_behind_a_peer_copy_ignores_preferred_wait_but_not_metered`.
- Deferred (owner): a Release assigned to two Intents can get two concurrent workers in one pass iteration (Python excluded it), so it may download twice. **Owned by** [`.scratch/architectural-consistency/issues/02-fill-pass-executor.md`](../../architectural-consistency/issues/02-fill-pass-executor.md).
