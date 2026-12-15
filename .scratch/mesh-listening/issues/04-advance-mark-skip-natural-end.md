# 04: Advance — Mark played / natural end / Skip

**What to build:** Skip, Mark played, and natural end retire the mesh **Current Release** into Playlog past (Skipped or Played + Last heard), run Sequence fillup on every Intent that listed it, then set a new Current from the **Focused Intent** (local File on the authoring Device preferred; Sequence[0] stopped if none local; nothing left → no Current, stopped). No wrap. Skip is immediate sticky Skipped (pending delay removed). Past rows record source Intent id for later Previous.

**Blocked by:** 02 — Focus intent + Playlog upcoming = Sequence; 03 — Play intent + Pause / Stop Listening mode

**Status:** ready-for-agent

- [ ] Mark played / natural end: Played + Last heard + past + fillup + new Current from Focus; mode `playing` when local File else `stopped`
- [ ] Skip: immediate sticky Skipped + past + same advance spine; no 5-minute pending skip
- [ ] Advances follow Focused Intent for the next Current even if Current was from another Intent
- [ ] No wrap when Focus Sequence exhausted
- [ ] Drop still refuses mesh Current; automated listen/playlog tests green

## Acceptance

Playing Jazz while Focused on Techno: Skip → Jazz in past as Skipped, new Current from Techno, peers agree after sync. Mark played / natural end same with Played. Empty/exhausted Focus → stopped, no offset 0. No wrap.
