# 02: SequenceCommitter owns fillup spine and deferred fillup

**What to build:** All-Intent and single-Intent Sequence fillup (and deferred/background fillup after advance) live on SequenceCommitter. Cache fill no longer owns Sequence commit ceremony—only the fill pass and `request_fill`.

**Blocked by:** 01 — SequenceCommitter owns Drop and Queue

**Status:** ready-for-agent

- [ ] `commit_fillup_*` / equivalent spine is one implementation on SequenceCommitter
- [ ] Deferred fillup schedule + exclude coalesce owned by SequenceCommitter (or called only through it)
- [ ] Cache fill does not open journal hold to run Sequence fillup
- [ ] Skip / Mark played / Reject still fillup; Skip reply remains unblocked in production path
- [ ] Thin single-Intent fillup/rebuild wrappers folded or deleted where they only duplicated the spine
