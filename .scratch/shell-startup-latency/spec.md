Status: resolved (tickets 01-06 complete)

# Shell startup latency (interactive-ready)

## Problem Statement

Android cold start (full SKU) reaches a painted Shell before play is reactive. A single `hostExecutor` lane serializes `bridgeStart`, yt-dlp prep, hub hard seeds, and discovery. FFI `SESSION` is released across `syncCatalog` / peer RPCs / takeover ([shell-action-latency](../shell-action-latency/spec.md) ticket 04) but **not** across `refreshDiscovery` / `follow_discovered` or `cacheSupplyHeadline` / `live_peers` meets — so first interactive invokes queue behind peer HTTP (up to ~10s IO timeout per Locator). Half-applied deferrals leave an attach-time full `cacheSnapshot` on the cold path ([host-queue-peer-meet-stall](../host-queue-peer-meet-stall/spec.md) fixed Journal-during-meet for `peersSnapshot`, not this SESSION/discovery gap). Startup policy lives as `main.dart` statement order; Device boot treats “started” as fully reconciled (migrate + presence + yt-dlp) before the Shell can proceed.

## Solution

Reach **Shell interactive-ready**: UI reacts to play; Player has issued `coverPath` so Cover hydrate’s background ensure may have started. Not first paint; not fill-complete.

1. Instrument the Android host lane; confirm the stall before changing discovery/headline behavior.
2. Offload discovery + headline peer HTTP off the host invoke lane (core background path; do not split `hostExecutor`); discovery commit reuses sync finish. Ticket `01` showed SESSION-release alone is insufficient on serial host queues.
3. Deepen a Shell interactive-ready module; remove attach-time full `cacheSnapshot`; overlap hub seed and media.
4. Phase Device boot: `bridgeStart` / `CoreSession::start` returns **cold-ready** (including legacy blob migrate); warm = presence under `hold()`, origin cookies, yt-dlp prep, discovery.
5. One **Peer-online** module owns live-peer truth, FGS gates, and Metered.
6. CatalogJournal **BootReport** (log/metric): snapshot hit vs full replay; no Shell chrome.

## User Stories

1. As a listener on Android, I want Play / resume to respond soon after launch even when a trusted Peer Locator is stale.
2. As a listener, I want Current cover hydrate to start without waiting on fill or a full Cache walk.
3. As a Device, I want cold-ready (Bag + CatalogJournal + Peer listener + library prefs) before warm reconcile / yt-dlp / discovery.
4. As an agent, I want one Peer-online owner so FGS / Metered / live peers stop spanning Dart, Kotlin, and core side effects.
5. As a dogfooder, I want a BootReport so silent full Event-log replay is visible after projection-version bumps.

## Implementation Decisions

- **Bar:** Shell interactive-ready (play reactive + `coverPath` issued). First frame may precede it; peers/cache chrome may be empty until warm notices.
- **Order / graph:** tickets `01`→`02`→`03`→`04`; then `05` ∥ `06` (both blocked by `04`).
- **C1 (02):** only `refreshDiscovery` / `follow_discovered` and `cacheSupplyHeadline` / `live_peers`. Peer HTTP must leave the host invoke thread free (core-owned background + notices). SESSION-release may help in-process but is not the acceptance bar. Discovery post-ingest uses the sync finish spine (kill dual entry point). Do not split `hostExecutor`.
- **C3 (04):** no new Shell polling verb; start success = cold-ready. Cold-ready includes legacy blob migrate. Warm = presence reconcile (under Journal `hold()`) + origin cookies; yt-dlp `prepareYtdlpForOrigin` moves off the host lane, running after the start reply.
- **C4 (05):** coordinator `attach` never full-`cacheSnapshot`; Cache fill status via ShellViewHub / light notices.
- **C5 (06):** BootReport log/metric only; presence `hold()` already in `04`.
- **Glossary:** land in CONTEXT with the introducing ticket — Shell interactive-ready (`03`), cold-ready / warm (`04`), Peer-online (`05`).
- **ADRs:** keep ADR-0001/0008 disposable snapshot authority; ADR-0013/0014 in-process Rust; no Chaquopy reopen; no HTTP boot path.
- **Delivery:** `/implement-spec` on `integrate/shell-startup-latency`; one worktree implementer per ticket; merger resolves tickets.

## Testing Decisions

- `01`: human/device probe logs in `## Answer` (stall pointer) before `02` code.
- `02`: Rust tests that play/Rate/Skip can complete while discovery/headline meet is in flight; discovery uses sync finish; no hostExecutor split.
- `03`: Flutter tests for interactive-ready ordering; no `cacheSnapshot` on coordinator attach cold path.
- `04`: start returns after migrate and before reconcile/yt-dlp; presence announce batched under `hold()`.
- `05`: Peer-online single owner; Metered + FGS gates through that interface.
- `06`: BootReport distinguishes snapshot vs full replay (unit on Journal boot).
- After merge: Android full-SKU cold-start smoke vs interactive-ready; macOS smoke green.

## Out of Scope

- Splitting `hostExecutor` into a thread pool
- Intent composer / visual polish chrome
- Changing Event-log authority or inventing a third Catalog source of truth
- Desktop-first measurement as the acceptance bar
- Async Event append / crash-lossy write queues

## Work order

| ID | Slug | Blocked by |
|----|------|------------|
| 01 | android-host-lane-probe | — |
| 02 | session-release-discovery-headline | 01 |
| 03 | shell-interactive-ready | 02 |
| 04 | phased-device-boot | 03 |
| 05 | peer-online-module | 04 |
| 06 | journal-boot-report | 04 |

## Related

- [shell-action-latency](../shell-action-latency/spec.md) — SESSION-release for syncCatalog / peer RPC / takeover
- [host-queue-peer-meet-stall](../host-queue-peer-meet-stall/spec.md) — Journal/`peersSnapshot` meet stall (resolved; incomplete vs this gap)
