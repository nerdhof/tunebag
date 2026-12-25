# 02: SequenceCommitter owns fillup spine and deferred fillup

**What to build:** All-Intent and single-Intent Sequence fillup (and deferred/background fillup after advance) live on SequenceCommitter. Cache fill no longer owns Sequence commit ceremony—only the fill pass and `request_fill`.

**Blocked by:** 01 — SequenceCommitter owns Drop and Queue

**Status:** resolved

- [x] `commit_fillup_*` / equivalent spine is one implementation on SequenceCommitter
- [x] Deferred fillup schedule + exclude coalesce owned by SequenceCommitter (or called only through it)
- [x] Cache fill does not open journal hold to run Sequence fillup
- [x] Skip / Mark played / Reject still fillup; Skip reply remains unblocked in production path
- [x] Thin single-Intent fillup/rebuild wrappers folded or deleted where they only duplicated the spine

## Comments

Merged onto `integrate/deepen-listen-architecture` in `975f1b1` (`--no-ff`; ticket commits `95cdc87`, `6ebad06`, merge `06861c5`).

- SequenceCommitter owns the fillup spine (`commit_fillup`, `commit_fillup_all`, `fillup_after_retire`) and the deferred/coalesced fillup pass. Cache fill no longer runs Sequence fillup.
- Merge was conflict-free (ticket branch already contained integrate at `f498b9a`). Ticket 07 remux refuse (`ensure_seekable` calls in `cache_fill.rs`) is preserved; `media_remux.rs` and `fill_seekable.rs` untouched.
- Post-merge on macOS: `cargo test -p tunebag-core --no-fail-fast` green (34/34 binaries) on the final run. `previous_restore` is flaky (`mix has no local file`): 7/30 failures post-merge vs 14/30 on pre-merge `f498b9a`, so pre-existing and not introduced here. `fill_seekable` 9/9.
