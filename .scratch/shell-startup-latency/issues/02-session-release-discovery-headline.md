# 02: Offload discovery / headline peer HTTP off the host invoke lane

**What to build:** Ticket `01` showed releasing FFI `SESSION` alone does **not** unblock Play on Android/macOS: every core invoke shares one host thread (`hostExecutor` / `hostQueue`), so Play waits behind `refreshDiscovery` even if SESSION is free. Do **not** split `hostExecutor` (spec out of scope).

Deepen so **`refreshDiscovery` / `follow_discovered`** and **`cacheSupplyHeadline` / `live_peers` meets** run peer HTTP on a **core-owned background path** (not the host invoke thread). The host invoke should return promptly (accepted / cached snapshot / in-flight); completion reports through existing section notices (or the same notice spine sync already uses). Discovery post-ingest must reuse the **sync finish** spine (not thinner `after_peer_pull`-only). Also keep/extend SESSION-release across that background HTTP where SESSION would otherwise be held — but the acceptance bar is **host lane free for play/Rate/Skip while meet is in flight**, not SESSION-release by itself. Do not fold migrate/reconcile into this ticket (`04`).

**Blocked by:** 01

**Status:** resolved

- [x] `refreshDiscovery` / `follow_discovered` peer HTTP does not occupy the host invoke thread for the meet/pull duration
- [x] `cacheSupplyHeadline` / `live_peers` meets likewise off the host invoke thread (or return without inline meet)
- [x] Discovery post-ingest uses sync finish (one sync entry point)
- [x] Rust tests: play/Rate/Skip invoke can complete while a discovery meet is in flight (host-lane / SESSION model as tested in-process)
- [x] No second `hostExecutor`; no host threading split

## Comments

- Revised after [01 Answer](./01-android-host-lane-probe.md): SESSION-only is insufficient on serial host queues.
- Continues [shell-action-latency 04](../../shell-action-latency/issues/04-session-takeover-release.md); completes [host-queue-peer-meet-stall](../../host-queue-peer-meet-stall/spec.md) gap without splitting hostExecutor.
- Prefactor pointers: `ffi.rs`, `invoke.rs`, `pair_session.rs` (`refresh_discovery`), `peer_sync.rs` (`follow_discovered`), `cache_fill.rs` (`headline`, `live_peers`), explore notes at agent store `shell-startup-latency/explore-02-06.md`.
- Spec: `.scratch/shell-startup-latency/spec.md`.

## Answer

Draft (implementer, 2026-12-31). Not device-smoked.

**Change (core only; no Dart / Kotlin / Swift / C++):**

- `refreshDiscovery {ads}` queues the browse for a `tunebag-discovery` thread (single flight, latest browse wins) and returns `peersSnapshot` at once. New field `discovering` is true until the pass lands; the pass ends with a `peers` notice.
- `cacheSupplyHeadline` no longer meets inline. It answers from the last probe and starts a `tunebag-live-probe` thread; a changed live set marks `peers` + `cache`.
- One `catalog_maintenance::finish_sync` serves `syncCatalog` and rediscovery (Reject deletes, expired device hours, `Synced` maintenance).
- Neither background thread takes FFI `SESSION`, so `ffi.rs` is unchanged.
- Session stop closes `PeerSync`: a discovery pass still waiting on a Peer writes nothing when it wakes.

**Seams** (`tests/discovery_host_lane.rs`, plus a notice test in `ffi_notices.rs`): play / Rate / Skip complete while a discovery meet hangs; headline returns while a meet hangs, then sees a live Peer; rediscovery drops expired device hours. Existing tests' `browse` helpers now wait for `discovering: false`.

**Behavior changes:**

- The first headline before any probe says `waiting_for_peer` even if the Peer is up. The Shell's 1.5 s `cache` notice floor can drop the correcting notice; no widget paints the headline today.
- Peers "Scanning LAN…" now covers the NSD browse only; candidates and status arrive by notice.
- Discovery errors go to Activity, not to the invoke's caller.

**Not covered (outside C1, still on the host lane):** `syncCatalog`, `peerPlayhead` / `peerPause` / `peerPlay` / `peerMarkPlayed` / `peerSkip`, takeover fetch inside play verbs, and pairing join / confirm. Their `SESSION` release does not free the single host thread (see `01`), so Play can still queue behind them.

**Open:** the peer nudge (`POST /api/sync`) still ends in `after_peer_pull`, so there are still two post-ingest paths. C1 scopes this ticket to discovery; moving the nudge onto `finish_sync` would delete `after_peer_pull` but make nudged pulls redraw with per-Event Peer nudges, which `apply_rebuild_unfilled_unattended` avoids on purpose.

**Pre-existing test failures on `integrate` (`bc05bb6`, before any edit):** `annotate_notices::annotate_verbs_notify_exactly_the_sections_their_events_touch` (every run), `catalog_maintenance::tests::rejected_release_fills_up_before_the_verb_returns` and `playlog_listen::skip_is_an_immediate_sticky_skipped_and_advances_from_the_focused_intent` (intermittent). Each failed once in a full run under load after the change, on paths this ticket does not touch: `metered_abort::metered_aborts_non_allowlisted_origin_to_pending_then_unmetered_rekicks` (10/10 alone) and `origin_download::ytdlp::tests::cancel_honors_stdout_progress_lines`.
