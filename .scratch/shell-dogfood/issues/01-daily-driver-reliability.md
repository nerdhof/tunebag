# 01: Daily-driver reliability (macOS Shell)

**What to build:** Use the packaged macOS Shell as the real player for a stretch — **on `tunebag-core` (Rust)** after ticket 08’s green slice is green and the daily-driver default has flipped. Gate on the daily loop; file blocking friction as narrow one-acceptance issues. Do not open a UI cleanup or design epic.

**Blocked by:** —

**Status:** resolved

- [x] Ticket 08 green + macOS default flipped to Rust (Python escape hatch only; human GUI pass accepted 2026-12-13)
- [x] Playlog → play / skip / seek / album advance holds for real listening sessions
- [x] Rate / Tag / Reject / Drop from Playlog stay trustworthy mid-listen
- [x] Cache fill under Metered + Fill now / Fill all completes without mysterious stalls
- [x] Peers pair / Sync / peer-preferred fill work when a second Device is available (even if full Android smoke is ticket 02)
- [x] Each blocking break filed as a surgical scratch issue (playback / fill / peers / hub paint)—not a polish epic
- [x] After sticky use (~1 week), note whether density chrome (ticket 03) or a LATER packing feature hurt more

## Answer

**Gist (2026-12-13).** Human dogfood: ~1 week sticky use on the Rust-backed macOS Shell; daily-loop gates (Playlog, annotate, cache fill, peers) are fine. No new density-chrome or LATER packing pain named as the next focus — ticket 03 already resolved; promote only if later dogfood names something. Open residual from earlier dogfood: [07-shell-ui-memory-75gb](07-shell-ui-memory-75gb.md) (`needs-info`). Product focus moves to Android host of the same crate (ticket 07) / multi-device pack (ticket 02) per the tracker order.

## Working notes

**Backend (ticket 08/09):** the packaged macOS Shell now hosts the Rust Device core by default; dogfood stickiness runs on Rust. Escape hatch: `TUNEBAG_CORE_BACKEND=python`. Catalog / Intents / Activity tabs and the Metered switch are `NotImplemented` on Rust (`isMetered` reports `supported:false`, so the "Cache fill under Metered" checkbox cannot be exercised on Rust: use the Python escape hatch for it) (matrix in `crates/tunebag-core/README.md`); file one that blocks listening as its own issue, or fall back to Python for that session.

**Loop to dogfood**

1. Playlog — play, pause, skip, seek, album track advance
2. Annotate — Rate / Tag / Reject (confirm) / Un-reject / Drop on upcoming
3. Cache — Metered on/off, Fill now / Fill all, watch progress and failures
4. Peers — when a second Device exists: pair, Sync, peer fill preference

**When something breaks**

1. One scratch issue, one acceptance.
2. Prefer the owning feature dir (e.g. playback, cache-fill, peer-cache-file-share, shell-view-hub) when the bug belongs there.
3. Keep fixes on `integrate/shell-view-hub` until that branch is closed.

**Filed from dogfood**

- [04-seek-while-playing](04-seek-while-playing.md) — scrub while playing no-ops; pause → seek → unpause works.
- [05-release-cache-memory-pin](05-release-cache-memory-pin.md) — Shell RSS grew with Cache size (~75GB); `_memory` pinned every Mix blob.
- [06-rss-cache-sized-after-heap-unpin](06-rss-cache-sized-after-heap-unpin.md) — ~68GB again after 05; measured: unbounded peer copies; capped `PEER_COPIES=2`.
- [07-shell-ui-memory-75gb](07-shell-ui-memory-75gb.md) — harness flat, Tunebag.app ~75GB; attribute Flutter vs embed Python vs mapped files.

**Done when**

macOS Shell **on Rust** is sticky enough that listening no longer falls back to the companion for ordinary sessions, and open blockers are filed surgically (or fixed).
