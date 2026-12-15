Status: ready-for-agent

# Mesh listening (Focused Intent / Current Release / Listening mode)

## Problem Statement

Listeners using several paired Devices cannot share one coherent Playlog story. Intent focus and “what is current” are mostly local; upcoming is clipped to each Device’s Assignment (hours); Skip waits before Sequence changes; and “Switch to intent” both browses and plays. The result is inconsistent cross-device behaviour and an unintuitive on-device model for pause, stop, skip, mark played, and previous.

## Solution

Ship ADR-0017: mesh-wide **Focused Intent**, **Current Release**, and **Listening mode** on the Event log (decode stays on-device). **Focus intent** only changes which Intent’s full **Sequence** upcoming shows. **Play intent** / row ▶ / advances / Previous-restore move Current and may yield peers. Playlog past holds Played and Skipped; Assignment stays Cache/budget only.

## User Stories

1. As a listener, I want the Playlog Intent dropdown to **Focus intent** on the Event log, so that every paired Device shows the same upcoming Sequence for that Intent.
2. As a listener, I want Focus intent not to change the Current Release, so that I can browse another Intent’s queue without stealing the song.
3. As a listener, I want Focus intent never to ask peers to yield, so that focusing does not pause another room’s speaker.
4. As a listener on a Device with zero hours on an Intent, I want to see that Intent’s full upcoming Sequence when it is Focused, so that hours do not hide the plan.
5. As a listener, I want Playlog upcoming to follow Sequence order (not Assignment), so that the queue I see matches the shared plan.
6. As a listener, I want Playlog offset 0 to show the mesh Current Release when one exists, so that all Devices agree what “now” is.
7. As a listener, I want offset 0 to remain visible even when Current belongs to a different Intent than Focus, so that cross-Intent lag is understandable.
8. As a listener, I want upcoming not to duplicate Current when Current also appears in the Focused Sequence, so that the list stays clean.
9. As a listener, I want **Play intent** to make the Focused Intent’s Sequence head the Current Release and start audible play on this Device, so that “play this Intent” is explicit.
10. As a listener, I want Play intent to pull the first complete local File in the Focused Sequence to the front when needed, so that play can start from something I actually have.
11. As a listener, I want Play intent to set Current to Sequence[0] in stopped mode with a not-local message when nothing is local, so that I see why play did not start.
12. As a listener, I want Playlog row ▶ to move that Release to Focused Sequence[0], set Current, and play (with yield), so that picking a row means “play this next as head”.
13. As a listener, I want Catalog Queue without play to keep placing Releases without Focus/Play intent, so that queue editing stays separate from transport.
14. As a listener, I want Pause to set mesh Listening mode to paused and keep playhead, so that resume continues where I left off on any Device that takes the speaker.
15. As a listener, I want Stop to keep Current, set mode stopped, and rewind Playhead to 0, so that the next Play starts from the beginning of the same song.
16. As a listener, I want Stop not to clear Focused Intent, so that Stop is not “leave the Intent”.
17. As a listener, I want at most one Device audibly decoding when mode is playing, so that two speakers do not fight.
18. As a listener, I want Play / Resume / Play intent on a second Device to yield the first, so that the speaker moves without necessarily changing Current.
19. As a listener, I want Mark played to put Current in past as Played (with Last heard), so that finish-now matches natural end for history.
20. As a listener, I want natural end of Current to Mark it Played and advance, so that the queue keeps moving without a tap.
21. As a listener, I want Skip to put Current in past as Skipped immediately (sticky, no delay), so that abandon is durable and peers see it now.
22. As a listener, I want Skip not to count as Played or emit Last heard, so that stats stay honest.
23. As a listener, I want every advance (Skip / Mark / natural end) to run Sequence fillup on every Intent that still listed the retired Release, so that queues stay consistent mesh-wide.
24. As a listener, I want the next Current after an advance to come from the Focused Intent, even if the retired Current was from another Intent, so that Focus drives where listening goes next.
25. As a listener, I want advances to prefer the first complete local File on the authoring Device (pulled to Sequence front), so that continue usually keeps playing.
26. As a listener, I want advances with no local File to leave Current at Focus Sequence[0] stopped with a not-local message, so that the head stays defined.
27. As a listener, I want advances with an empty or exhausted Focused Sequence to clear Current and stop with a nothing-left message, so that empty Intents are obvious.
28. As a listener, I want advances never to wrap the Focused Sequence, so that the end of the plan is a real stop.
29. As a listener, I want past rows for Played and Skipped with distinct chrome, so that I can tell finished from abandoned.
30. As a listener, I want each past row to remember its source Intent, so that Previous knows where to restore.
31. As a listener, I want Previous on a past row to clear sticky Played or Skipped, place the Release at that Intent’s Sequence[0], Focus that Intent, set Current, and play (yield), so that “back” undoes leave-the-head.
32. As a listener, I want Drop to remain upcoming-only and refuse the mesh Current Release, so that removing Current is always Skip.
33. As a peer Device, I want Focus / Current / mode Events to merge LWW mesh-wide, so that sync converges to one story.
34. As a peer Device, I want playlog/player section notices when those Events apply, so that the Shell refreshes without ad-hoc polling.
35. As a developer on the Python escape hatch, I want projection of the new Events so Rust↔Python bags interop, so that sync does not drop Focus/Current/mode.
36. As a dogfooder, I want UI-ACTIONS and companion controls to name Focus intent and Play intent correctly, so that docs and chrome do not contradict CONTEXT.

## Implementation Decisions

- Canonical product rules live in CONTEXT.md and ADR-0017; this spec does not reopen the grill.
- Tracker: `.scratch/mesh-listening/` tickets 01–06 (01 events/projection → 02 Focus+Playlog Sequence ∥ 03 Play intent+Pause/Stop → 04 advances → 05 Previous → 06 docs/companion/two-bag).
- Rust Device core is the product host; Python gets Event types + Catalog projection floor for interop (same pattern as cache-presence).
- New Catalog fields: Focused Intent id, Current Release id (nullable), Listening mode (`playing` | `paused` | `stopped`). Mesh-wide LWW by signed author time then `(device_id, seq, event.id)`.
- Device-core verbs (names may match invoke matrix style): Focus intent; Play intent; existing pause / stop / skip / markPlayed / reportReleaseEnd reshaped to mesh rules; Previous-restore; playlog snapshot reads Catalog Focus/Current/mode and Focused Sequence for upcoming.
- Playlog past includes Played and Skipped; past entries carry source Intent id from advance time.
- Immediate sticky Skipped on Skip; remove pending Skip delay / commit-pending path from the product model.
- Peer yield remains best-effort on audible Play paths only (Play intent, row ▶, Previous-restore, Resume/Play that make this Device the speaker, advances that set mode `playing`). Focus never yields.
- Assignment / device hours unchanged for Cache fill; Playlog upcoming ignores Assignment.
- Shell: Playlog dropdown → Focus intent; separate Play intent control; Intents cover “play” uses Play intent; decode stays in Shell playback supervision.
- Drop / Queue: refuse mesh Current; Queue still does not Focus or Play.

## Testing Decisions

**Primary seam (prefer only this for behaviour):** Device core API — playlog / player snapshots and verbs (`focusIntent`, `playIntent`, pause, stop, skip, markPlayed, reportReleaseEnd, previous-restore, beginTransport/play paths as reshaped). Assert external JSON/Catalog outcomes and section notices; do not assert internal Playback struct fields.

**Secondary seam:** Shell controllers (Playlog / playback) only for “dropdown calls Focus intent” vs “play control calls Play intent” wiring—behaviour already proven at Device core.

**Sync seam:** Existing two-bag / peer sync proofs — Focus/Current/mode and Sequence after advance appear on the peer after Event pull.

**Good tests:** external behaviour only (Catalog + playlog items + mode + refuse reasons + yield fail-open). Prefer extending playlog/listen and event interop prior art over new frameworks.

**Prior art:** playlog listen tests, peer yield tests, event/projection interop, two-bag proof, Shell playlog controller tests, cache-presence Event+projection ticket shape.

**Out of test scope here:** pixel chrome, companion as primary product surface, sample-accurate cross-device playhead streaming.

## Out of Scope

- Visual polish and Intent edit composer chrome.
- Replicating the decoder clock or streaming playhead as continuous Events.
- Changing Drop / Queue meaning beyond Current-refuse alignment.
- Full companion product rewrite (parity / non-lying chrome only).
- Per-Device Focus (rejected in grill; mesh Focus is the product).
- Restoring the 5-minute pending Skip delay.

## Further Notes

- CONTEXT.md and ADR-0017 already record the domain decision; ticket 06 updates UI-ACTIONS to match.
- Ticket 01 can land green with Catalog-only tests before Shell moves.
- Tickets 02 and 03 may proceed in parallel after 01.
- Confirm test seams: Device core API as primary; Shell wiring secondary; two-bag for sync. Say if you want Shell-only or companion HTTP as an additional required seam.

## Comments

- **2026-12-16:** Grilled in chat; CONTEXT + ADR-0017 + tickets 01–06 published; `/to-spec` expanded this file.
