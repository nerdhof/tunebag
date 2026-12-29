Status: resolved

# Shell action latency (sync Events, async maintenance)

## Problem Statement

After `shell-ui-responsiveness`, UI taps can still wait on Sequence fillup (Reject / Drop / Queue), heavy `mixesSnapshot` hard pulls, Soft→Hard sweeps on read paths, and FFI `SESSION` held across takeover / peer player HTTP. Peers only need eventual consistency via the Event log.

## Solution

Keep primary Events (+ in-memory Catalog project) on the invoke reply path. Defer Sequence fillup / prune / Cache kick where the runner is live. Shell pending chrome first; hard refreshes with `awaitRefresh: false`. Release FFI `SESSION` during peer HTTP (syncCatalog, peer RPCs, takeover fetch). Cheapen snapshot reads (no Soft→Hard on mixes/playlog; O(n) artist counts).

## User Stories

1. As a listener, I want Reject / Drop / Queue to unlock the UI before fillup tops up budgets.
2. As a listener, I want Catalog Rate / Tag chrome without waiting on a full mixes hard pull.
3. As a listener, I want Rate / Skip while a Peer playhead fetch is in flight, so one slow Peer does not stall the host lane.
4. As a developer, I want Drop/Queue to append the place `SEQUENCE_BUILT` on the verb, then top up in the background.

## Implementation Decisions

- Durability: sync primary Event(s); no crash-lossy async Event append.
- Rejected fillup uses the same `defer_fillup_all` runner as Retired.
- Drop/Queue: `place_drafts` on verb; `schedule_fill_only` for top-up (no retire-delete on Drop excludes).
- Shell: `runPending` defaults `awaitRefresh: false`; `HubVerb.queue`; soft apply keeps annotate pending.
- Tracker tickets `01`–`05` match the plan work items.

## Testing Decisions

- Rust: `deferred_fillup` covers Reject / Drop / Queue background; annotate Soft→Hard read-path negative; existing Drop/Queue / play_intent / peer_yield stay green.
- Flutter: `shell_view_hub_test` for awaitRefresh false + soft pending preserve + Drop-gone soft clear.
- After merge: human smoke Skip / Reject / Catalog Rate / Drop on packaged macOS.

## Out of Scope

- Async Event append / crash-lossy write queue
- Intent edit / Artist delete fillup defer
- Intent composer chrome / Candidate-B pushed Catalog payloads
- Companion HTTP path
