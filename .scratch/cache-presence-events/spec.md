Status: resolved

# Cache presence Events (`release_cached` / `release_uncached`)

## Problem Statement

Cache fill discovers Peer supply by HEADing every live Peer per missing Release. Restricted SKUs wait on coarse `POST /api/fill` nudges and re-probe. There is no replicated index of who holds complete Files.

## Solution

Announce presence on the Event log; project `cache_holders`; Rust fill uses holders-first (by priority) then fallback; kick fill on foreign `release_cached` for assigned missing Releases. Python: Event type + projection floor only.

## User Stories

1. As a Device that finishes caching a Release, I want Peers to learn I hold it without them probing everyone.
2. As a restricted-SKU Device waiting on Peer supply, I want fill to kick when a `release_cached` arrives for an assigned missing Release.
3. As Cache fill, I want to try announced live holders first (priority order), then fall back to other live Peers, still HEAD before GET.

## Implementation Decisions

- ADR-0015; wire payload `{ "mix_id" }`; author = holder.
- LWW `cache_holders` per `(mix_id, device_id)`; clear on unpair.
- Rust emit + consume; Python floor for sync interop.
- Tickets: 01 event/projection, 02 emit+reconcile, 03 fill consume+kick, 04 docs (CONTEXT/ADR done with tracker).

## Out of Scope

- Python emit / holders-first fill.
- Cover-byte announce; bulk inventory HTTP API.

## Comments

- **2026-12-15 (human):** Landed and verified across different real Devices. Tracker closed.
