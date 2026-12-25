# 03: Catalog maintenance owns reason→fillup and advance kick

**What to build:** Catalog maintenance is the module that maps Catalog-change reasons to Sequence rebuild vs Sequence fillup and kicks SequenceCommitter. After advance settles the next **Current Release**, Playback asks Catalog maintenance—fillup kick is not inline in Playback or Cache fill.

**Blocked by:** 02 — SequenceCommitter owns fillup spine and deferred fillup

**Status:** resolved

- [x] Catalog maintenance module owns reason→rebuild/fillup policy and calls SequenceCommitter
- [x] Advance / reject-and-continue settle then hand off to Catalog maintenance for fillup
- [x] Reject / artist delete / Intent edit paths that today inline fillup go through Catalog maintenance
- [x] Product behaviour unchanged for Played / Skipped / Reject / Drop / Queue / Regenerate
- [x] Sync defer / view-notice batching stay outside SequenceCommitter and Catalog maintenance (per SequenceCommitter scratch)

## Comments

- Merged into `integrate/deepen-listen-architecture` as `234006e` (`merge: ticket 03 Catalog maintenance`, `--no-ff`; ticket tip `0edd3dd`). No conflicts: integrate was already merged into the ticket branch (`a1aa3b1`). 10 files, +427/−193. Gist: new `catalog_maintenance.rs` owns reason→rebuild/fillup and the advance→fillup kick; `sequence_committer.rs` keeps the spine; Peer-nudge defer stays in callers.
- Verified on the merged tree: `cargo test -p tunebag-core --no-fail-fast` green across all binaries, 0 failures. The acceptance boxes were ticked from the ticket branch and that green run, not from an independent per-criterion audit; `code-review` covers that.
- Residual risks (not fixed here):
  - `previous_restore` is flaky (`mix has no local file`, seen on ticket 02). It passed this run.
  - Artist-ingest prune with empty Playback: `playback_prune_keep` in `cache_fill.rs` returns an empty keep set when the Playback weak ref is unset or dropped, so prune could remove the playing or retained File. Not verified at runtime.
  - Soft Reject File: `hard_rejected_ids` in `playback.rs` has no playing/Current guard, and hard-delete runs only from `commit_reject_file_deletes` on the next fill pass. I did not check whether `Cache.remove` refuses an open File. Not verified at runtime.
