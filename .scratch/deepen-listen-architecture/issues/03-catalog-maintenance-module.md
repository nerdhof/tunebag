# 03: Catalog maintenance owns reason→fillup and advance kick

**What to build:** Catalog maintenance is the module that maps Catalog-change reasons to Sequence rebuild vs Sequence fillup and kicks SequenceCommitter. After advance settles the next **Current Release**, Playback asks Catalog maintenance—fillup kick is not inline in Playback or Cache fill.

**Blocked by:** 02 — SequenceCommitter owns fillup spine and deferred fillup

**Status:** ready-for-agent

- [ ] Catalog maintenance module owns reason→rebuild/fillup policy and calls SequenceCommitter
- [ ] Advance / reject-and-continue settle then hand off to Catalog maintenance for fillup
- [ ] Reject / artist delete / Intent edit paths that today inline fillup go through Catalog maintenance
- [ ] Product behaviour unchanged for Played / Skipped / Reject / Drop / Queue / Regenerate
- [ ] Sync defer / view-notice batching stay outside SequenceCommitter and Catalog maintenance (per SequenceCommitter scratch)
