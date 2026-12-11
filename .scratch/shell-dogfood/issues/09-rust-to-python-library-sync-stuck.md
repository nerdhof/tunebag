# 09: Rust → Python library Sync stuck (partial watermark)

**What to build:** Unblock Catalog catch-up when a Python Peer pulls a large Rust bag (real `~/.tunebag/laptop` dogfood). Peering and Rust playback work; Python Catalog stays truncated.

**Blocked by:** —

**Status:** resolved

## Fix (landed in worktree)

- Wire `limit` + `x-tunebag-truncated` on Event pull; clients loop and **ingest per batch**.
- Meet probe uses `limit: 1` (no full-log download).
- Python `sync()` serialized with `_sync_exec_lock`.
- Rust outbound `POST /api/sync` nudge after Sync / pair / non-playhead local Events.
- Python client/server also mirrored into main so `tunebag serve` picks it up.
- Restart `tunebag serve` + rebuild Flutter Shell against this worktree to dogfood.

**Spec:** dogfood of green-slice ticket 05/08 interop (Rust Shell ↔ Python `tunebag serve`)

## Observed (2026-12-10)

- Flutter Shell (Rust core) from worktree `tunebag-wt-rust-core-green-slice` on bag `~/.tunebag/laptop` (`0d8a5a87…`, ~96 573 Events, 3902 `mix_added`).
- Python peer: `tunebag serve --name testing` from main checkout on `~/.tunebag/testing` (`fda0b0c3…`).
- Pairing + locator OK (`testing` → `https://192.168.2.157:53956`; `laptop` → `https://127.0.0.1:8788`).
- **testing watermark stuck:** laptop author max seq **15272** (15 299 Events, ~2033 mixes). Missing contiguous suffix seq **15273…96516** (~81 274 Events, including ~1869 `mix_added`).
- Activity: Sync attempts during/before trust get `401` on Rust `POST /api/events/pull`; after pair, Sync starts and does not finish (`sync start` without `sync catalog end`). Overlapping UI `POST /api/sync` returns **500** while a long Sync is in flight.
- Isolated mTLS pull of the delta succeeds (~100 MB NDJSON / ~81k lines in &lt;1 s). Failure is catch-up **ingest / Sync ceremony / concurrency**, not meet discovery.

## Likely causes

1. **Monolithic pull + ingest** of a playhead-heavy real bag (one HTTP body, full parse, one Sync pass) — fragile under UI Sync and concurrent auto-sync.
2. **Rust does not outbound-nudge** Python (`POST {peer}/api/sync`) after `syncCatalog` / local appends — Flutter Sync only pulls; Python must Sync itself to get Rust-authored Events.
3. **UI Sync calls `agent.sync()` directly** (not single-flight `request_sync`), so a second Sync while one is running can 500.

## Acceptance

- [x] After pair, Python Peer Sync converges Catalog with Rust bag (mix/artist counts match; watermark reaches laptop tip) without manual bag surgery.
- [x] Concurrent Sync is single-flight (no 500 from overlap).
- [x] Rust Shell mutations / Sync nudge Python to pull (parity with Python `_schedule_auto_sync`).

**Resolved (2026-12-10):** human dogfood — Sync catch-up works after the worktree fix.

## Working notes

- Prefer chunked / looped Event pull (limit per response) over raising HTTP timeouts alone.
- Do not open a second `DeviceAgent` on a live serve bag while debugging (WAL / listener fights).

## Follow-up (listener across Shell restart) — landed in worktree

Restart used to drop Peer reachability: Rust only bound Peer HTTPS during pairing, and the port was ephemeral, so Python's Locator (`https://…:53956`) went stale.

- `CoreSession::start` always `ensure_listener`s.
- Port persists in bag `meta.peer_listen_port` (override with `TUNEBAG_PEER_PORT` when set).
- Busy saved port → OS-assigned fallback + persist new port.

**Dogfood:** rebuild Shell against this worktree. Existing Locators still point at the old ephemeral port once — re-pair once (or launch once with `TUNEBAG_PEER_PORT=<old>` if free) so Peers store the stable URL; later restarts keep that port. mDNS still deferred.

## Follow-up (InvalidSignature on Python ingest) — landed in worktree

Python Sync after watermark hit `InvalidSignature` on playheads like `position_seconds: 2975.1059999999998`. Cause: Rust Peer pull parsed durable JSON with `serde_json` (shifts that literal by 1 ULP to `2975.106`) and re-serialized — signed bytes no longer matched. Fix: pull serves stored `payload_json` rows as NDJSON without parse→re-serialize. Restart Shell to load the new dylib, then Sync again from `testing`.
