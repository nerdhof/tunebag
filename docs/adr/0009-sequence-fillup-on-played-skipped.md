# Sequence fillup on Played, Skipped, and Reject

Played, sticky Skipped, and Reject used to drive a full Sequence rebuild, which reshuffled upcoming Releases. Listening queues should stay stable: Catalog maintenance **drops** the retired Release from the Sequence, **keeps the relative order** of remaining queued entries, and **appends** new draws (**Sequence fillup**) only until cumulative duration meets the largest device budget, then refreshes Assignments. Played and Skipped sit at the back of their star bucket for those new draws; Rejected stay ineligible. Skip commits sticky Skipped **immediately** and runs fillup in the same advance (no delay); see [ADR-0017](0017-mesh-listening-focus-and-current.md).

The same keep-order fillup applies to **artist delete** (gone Releases already stripped from Catalog/Sequence; top up remaining Intents), **Intent edit / setHours** (drop entries that no longer match the filter; keep survivors; append until budget), and Drop / Queue. **Un-reject** is Sequence-neutral: the Release becomes eligible again but does not enter any queue until a later under-budget fillup or Regenerate.

Full Sequence rebuild remains for **Intent create** (no Sequence yet), peer/sync underfill paths that need a redraw (`commit_rebuild_unfilled`), and the companion **Regenerate sequence** verb (new seed + redraw of that Intent).

**Considered:** full rebuild after every Played / Skipped / Reject (previous behavior). Rejected because it reorders the upcoming queue and breaks “what I already queued stays queued.” Pending Skip delay before fillup — rejected in ADR-0017 (Previous-restore is undo). Full rebuild on Un-reject / artist delete / Intent edit — rejected for the same stability reason.

**Consequences:** `fill_sequence` / `provision_fillup` keep remaining queued order; Catalog maintenance `MARK_PLAYED` / `SKIP_COMMIT` / `REJECT_COMMIT` / artist delete call SequenceCommitter `commit_fillup_all` (or single-Intent fillup); Intent edit / setHours use fillup for that Intent; Un-reject appends `MIX_UNREJECTED` only.
