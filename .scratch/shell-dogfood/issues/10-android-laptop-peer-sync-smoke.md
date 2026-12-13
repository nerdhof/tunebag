# 10: Android laptop Peer Sync → fill → play (dogfood)

**What to build:** Unblock full SKU on a real phone pulling Catalog + Cache from a laptop Peer (`tunebag serve` on `~/.tunebag/laptop`), so ticket 07 acceptance smoke passes.

**Blocked by:** —

**Status:** resolved

## Acceptance

- [x] Phone (Rust `tunebag-core`) pairs with laptop Peer using a reachable locator (LAN, phone-initiated Sync when AP isolation blocks laptop→phone).
- [x] **Sync catalog** ingests laptop Explore assignment / sequence (Playlog upcoming not empty).
- [x] **Cache fill** from Peer completes; **playback** resolves local audio on phone.
- [x] Failures surface in Peers UI (per-peer sync errors / applied counts), not silent no-ops.

## Observed (2026-12-13)

- Device: **SM_G970F** (`dev.tunebag.shell` full SKU, Rust JNI host).
- Laptop: **Python** `tunebag serve` on bag `~/.tunebag/laptop` (`0d8a5a87…`), Peer listener **8788** (meta `peer_listen_port` still **53956** — stale).
- Symptom chain: Sync appeared to run (laptop log showed outbound `POST …/api/events/pull` to phone `:39765`) but Explore **upcoming stayed empty**; later `signature mismatch` on laptop playhead `4f7dae7f…` seq **15273**.

## Root causes

1. **Stale laptop locator on phone** — pairing / hints pointed at wrong port (`53956` / UI port) while live Peer is `https://<laptop-lan-ip>:8788`. Phone nudged laptop but did not pull laptop Catalog.
2. **Rust ingest aborted on Python playhead verify** — laptop bag is playhead-heavy; Python signed float literals (e.g. `2975.1059999999998`) do not round-trip through `serde_json` + Rust `signed_bytes()` (`2975.106`). Strict ingest failed the batch before assignment/sequence Events applied. Not related to pairing the separate **testing** Rust bag (`fda0b0c3…`).

## Fixes (worktree `integrate/rust-core-green-slice`, uncommitted at note time)

- Flutter Peers: show per-peer **locator**, **Save locator** (`rememberPeerLocator`), **syncCatalog** result snackbar / errors.
- Rust: refresh locator after successful pull; `syncCatalog` + `commit_rebuild_unfilled` heal empty assignments after ingest; **skip unverifiable playheads** on peer ingest (do not abort Catalog sync).
- Python: `/api/events/pull` emits durable **`payload_json`** (no `model_dump_json` re-serialize on pull).

## Answer

**Gist (2026-12-13).** After locator fix (`https://192.168.2.152:8788`), rebuilt APK, playhead-ingest relaxation, and **restart** `tunebag serve` for raw-wire pull: phone **Sync → cache fill → playback** works against the Python laptop Peer. Ticket **07** foreground smoke gate met. Follow-ups: Android background/FGS if fill dies when app backgrounded (07 decisions); proper cross-language playhead verify (float canonical parity) if playlog position sync from Python laptop matters on phone.

## Comments

- Human confirmation: cache fill and playback work on phone after the above (2026-12-13).