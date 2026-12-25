# Product UI actions (Shell)

Interaction contract for the packaged **Flutter Shell** (Device core API + ShellViewHub). Domain nouns live in root `CONTEXT.md`. This doc is the surface jobs, verb labels, action matrix, and reactivity rules.

The **listener app is the Shell** (see `docs/adr/0013-flutter-shell-packaging.md`). It hosts Device core in-process and calls the **Device core API**. Verb labels and the matrix below are the **semantic** reference for Flutter surfaces; transport is **not** HTTP/SSE. Section freshness uses the **Device core API** plus **ShellViewHub** (`CONTEXT.md`).

**Mesh listening (ADR-0017):** **Focused Intent**, **Current Release**, and **Listening mode** (`playing` | `paused` | `stopped`) are Event-log state shared by every paired Device. The verb labels below follow `CONTEXT.md` (**Focus intent**, **Play intent**, Pause, Stop, Skip, Mark played, Previous) and are implemented by the **Rust Device core** + Shell. The former Python companion browser UI is **removed**.

Implementation may lag; see **Gaps vs current code** at the end.

## Surface jobs

| Surface | Job |
|---------|-----|
| **Player** | Transport + annotate the *now-playing* Release; **Shell** title + annotate swipe: left Reject (confirm) / right Mark played (not cover / seek) |
| **Playlog** | Global past (Played and Skipped, distinct chrome) + mesh **Current Release** at 0 (playing / paused / stopped, if any) + the **Focused Intent**'s full **Sequence** upcoming from +1 (not Assignment); Focus intent select + Play intent; cover ▶ / ◀ Previous (matching past) / Queue next (uncached matching past) / ⇄ Focus (non-matching past) / ⏸; upcoming `#` Drop (hover); **Shell** row swipe (see Shell swipe map); companion touch left-swipe → ⊖ confirm / right-swipe → ▶ confirm; Cache under Length |
| **Catalog** | Browse/filter full Catalog; manage Artists (ingest/refresh/delete); annotate any Release; **Shell artist cover** ▶ (Play artist: adhoc Intent + Play intent when a local File exists) / enqueue (adhoc + Focus intent while Current keeps playing; idle mesh uses Play intent); release cover Queue (+ popup); **Shell** swipe map below; companion hover upper/lower + touch left/right swipe → confirm → matching-Intent picker |
| **Intents** | Define plans; assign device hours; Regenerate sequence; cover hover Play intent; **Shell** card right-swipe → Play intent; Shared sequence left Drop / right Bring to front (+ ↑ cover); companion touch right-swipe → green ▶/⏸ confirm; Fill now; Fill all |
| **Cache** | Inspect File completeness; Metered; Fill all; **Shell** mix row left-swipe → Reject (confirm) |
| **Activity** | Observe local agent work (fills, syncs) — read-only |
| **Peers** | Trust lifecycle (pair/unpair) + Sync |
| **About** | Domain explanation — not an action surface |

## Shell layout

Companion `index.html` chrome (not action surfaces themselves):

1. **Sticky status bar** — `[icon menu]` · `device vX.Y.Z ⇄N` · cache (`N ♪ · duration · size`). Quiet degraded cue on version. Progressive hide on narrow viewports; hover `title` keeps full text.
2. **Player** — under the status bar; no section title. Layout stays cover | title+meta above seek+controls. Soft-compacts fold-first from focus-pane wheel/scroll (continuous, short range): cover scale 1→½, then album track titles fade/collapse while the table’s first row stays put and more rows appear as the player shrinks; only then does table content scroll. On narrow viewports (≤40rem), Player annotate (Rate / Reject / Tag) also collapses with that label phase so folded chrome can shrink; wider layouts keep annotate while folded (cover stays large enough). Expanded Player keeps annotate; Playlog / Catalog annotate rows are unchanged. Playlog home is the default −2 scroll (player fully shown). Collapse depth sticks across tab switches until the newly active pane is scrolled; height change is absorbed by the flex shell. When the active pane is past home or the player is folded, a floating `⌃` restores home scroll and full player size.
3. **Focus tabs** — companion shell fills the viewport (no page scroll). Playlog (default) | Intents | Catalog | Cache | Peers | Activity; hash-backed (`#playlog` …); icon-only labels on small screens. Filters / Actions stay above each tab’s list (Peers: Sync; Activity has no toolbar). Playlog Filters: `[select] [▶ Play intent]` (the select is **Focus intent**; ▶ is **Play intent**; no label). **Shell:** that Playlog toolbar is **top** on wide layouts and **bottom** of the Playlog pane on narrow (above Player / bottom nav); Player chrome has no Focus select. **One scrollport:** each tab’s pane scroller moves table/list rows (remembered `scrollTop`; thead / Playlog current sticky in-pane; stable scrollbar gutter). Pane scroll/wheel also soft-collapses the Player (fold-first). **Playlog default (−2):** first visit / intent change scrolls the Playlog pane so −2 sits under its thead. Past home (or folded player): floating `⌃` jumps that pane home and fully expands the Player. Re-clicking the already-selected tab does the same (pane home + full player).

## Verb glossary

Canonical UI labels (tips / accessible names). Domain meaning in parentheses where useful.

| UI verb | Meaning |
|---------|---------|
| **Rate** | Set Rating 1–5 on a Release |
| **Tag** | Add/remove Tag on a Release |
| **Reject** | Confirm-click destructive (× → 💥): arm, then confirm → append Reject Event. On **Player**, also advances to the next Current (same settle as Skip / Mark played; no sticky Skipped / Played / Last heard) so decode leaves the rejected Release immediately |
| **Un-reject** | Clear Reject on a Rejected Release (lists only) |
| **Play** / **Pause** / **Stop** / **Skip** / **Mark played** / **Seek** | Player transport on the mesh **Current Release**; Playlog cover hover ▶ / ⏸ also Play / Pause; on touch, Playlog right-swipe arms a green ▶/◀/⏸ confirm chip (tap to Play / Pause). **Play** / resume sets Listening mode `playing` here (peers yield; Current unchanged). **Resume from mode `paused`** (Player ▶, OS ▶, a resuming Playlog ▶, or remote Play from a Peer) is `resumeListening`: it starts at the paused Playhead **however old it is** (at or past the Release end: 0:00) and never picks another Release. It refuses when there is no Current, the mode is not `paused`, the resuming Device has no local File, or no Intent can hold the Current. It resumes under the first of: the Intent that Device was already playing that Release from; the Focused Intent (whether or not it lists the Release); an Intent whose Sequence lists it. The browsed Intent is not passed separately. A refused local ▶ is soft (no error, nothing starts); remote Play reports the refusal to the caller. **Pause** = mode `paused`, keeps the Playhead. **Stop** = mode `stopped`, keeps Current, rewinds the Playhead to 0:00; it does not clear the Focused Intent or mark Played. **Mark played** = Last heard + Played, then advance. **Skip** (Player button and OS Next share one Shell path): soft-first — within the first 10s with a stale Playhead bookmark → seek to the bookmark; else next Album track; else +5 minutes on a Mix / last track when room remains; a second Skip within 3s (or when soft seek would pass the end) is the hard Skip = immediate sticky Skipped (no Last heard, not Played), then advance. Player Skip chip: green fill in the first 10s while a bookmark seek is available; default glyph is `>>` (`fast_forward`, tooltip “Seek track”); after a soft Skip the icon becomes `>|` (`skip_next`, tooltip “Skip release”) with a seekbar-primary highlight that fades over the 3s arm window, then reverts to `>>`. Both hard advances retire Current into Playlog past with its source Intent, run Sequence fillup on every Intent that listed it, then set the next Current from the **Focused Intent** (first complete local File pulled to the Sequence front; else Sequence[0] `stopped` with a not-local message; else no Current, `stopped`); they never wrap. Natural end of Release = Mark played. Auto-resume uses a Playhead only when it is ≤10 minutes old; older positions stay as a green seekbar bookmark (`bookmark_seconds`). Resume from mode `paused` is exempt from that age gate. Seekbar sections use `|` lines (mouseover uses `onSurface` for track highlight so past and current stay readable; green for a stale bookmark); hover on the bar highlights the section and turns its edges into `[` `]`; the title (or bookmark MM:SS) sits under the rail front-aligned (last track back-aligns only when too wide; no ellipsis); hovering the current album track or a Mix shows a normal-color seek MM:SS under the cursor; first click arms/highlights only on touch; with mouse-over already highlighting, the first click seeks; second click / post-arm: non-playing track → start, playing track → seek inside; a tap near the live playhead or bookmark snaps there |
| **Focus intent** | Set the mesh **Focused Intent** (Event log). Shows that Intent's full **Sequence** as Playlog upcoming on every paired Device. Does **not** change Current Release or Listening mode, does not start audio, and never asks peers to yield. **Playlog Intent select** commits Focus intent |
| **Play intent** | Make the Focused Intent's **Sequence** head the **Current Release** and play it on this Device (first complete local File pulled to the front; else Sequence[0] with mode `stopped` + a not-local message), then peer yield. **Playlog ▶** (beside the select) and **Intents cover ▶** (hover; touch right-swipe → green ▶/⏸ confirm) are Play intent. The Playlog toolbar shows ⏸ (Pause, same as Player Pause) while the browsed Intent is playing; the Intents **Play intent** always plays that Intent, never just pauses. When the mesh is **paused** on a Current that is the Focused Sequence head, the toolbar ▶ (and row ▶ on that Current) **resumes** the playhead instead of re-running Play intent. **Playlog row ▶** (upcoming or past) is otherwise Play intent on that Release: it moves to Focused Sequence[0], becomes Current, plays (yield). Replaces the old Switch to intent / Play now conflation: browsing an Intent (Focus) and playing it (Play intent) are separate verbs |
| **Previous** | Playlog **past** row ◀ when the Release **matches the browsed Intent's filter**. Clears sticky Played / Skipped, places the Release at Sequence[0] of the **browsed / Focused Intent**, parks the displaced mesh Current at Sequence[1] of the Intent that lists it, sets Current, mode `playing` from 0:00, peer yield (Focuses only if not already). Undo for Skip / Mark played. Needs a local File; refuses Rejected / unknown / non-past. Past rows that **fail** the browsed filter show **⇄ Focus intent** instead (source Intent, or another matching Intent) — Focus only, no play; after Focus the cover becomes ◀ or Queue next. Past without a local File and matching filter: **Queue next** on the browsed Intent (not source). The device-local previous-File cushion only keeps bytes briefly for decode |
| **Regenerate sequence** | Full rebuild of Sequence / assignments for one Intent (explicit new seed). Played / Skipped / Reject / Drop / Queue / artist delete / Intent edit use Sequence fillup instead — keep remaining queue order, append only if device hours need it. Un-reject does not touch the Sequence |
| **Drop from sequence** | Remove one Release from this Intent’s Sequence (trim + Sequence fillup); not Played / Skipped / Reject; skipped for that fillup’s draws so it is not immediately re-appended; may re-enter on a later fillup or Regenerate. After commit the row greys out until refresh. **Hover:** confirm-click (⊖ → 💥) on Playlog upcoming `#` and Intent Shared sequence `#`. **Touch Playlog / Shell:** left-swipe past threshold arms a red ⊖ chip (tap to Drop); swipe is preview only. **Shell Intents Shared sequence:** left-swipe Drop (confirm) as well. Not for the live current Release |
| **Queue** / **Queue at front** / **Queue at back** / **Bring to front** | Place a Release at the front or back of one matching Intent’s Sequence (move if already present; then Sequence fillup). Does not Focus intent, Play intent, or change Current / Listening mode. **Hover Catalog cover:** upper half ↪ flipped = front, lower half ↪ = back → matching-Intent picker. **Companion touch Catalog:** left-swipe arms front confirm, right-swipe arms back confirm (tap chip → picker). **Shell Catalog:** right-swipe / cover opens Queue popup (front/back + Intent). **Shell Intent sequence:** Bring to front = Queue at front on **this** Intent (↑ cover + right-swipe); refuse live Current. Not for Rejected or the live current Release of that Intent |
| **Play artist** / **Enqueue artist** | **Shell Catalog artist cover:** create/replace a temporary **adhoc** Intent (artist filter, local 8h budget). ▶ when the artist has a complete local File → Play intent. Enqueue when none local → Focus intent only so the Current track finishes (fill may warm Releases); idle mesh (`stopped` / no Current) uses Play intent instead. At most one adhoc; deleted when Focus / Play intent moves elsewhere |
| **Keep intent** | **Shell Intents** overflow on an adhoc card: clear `adhoc` so the Intent becomes durable (survives Focus leave). Filter line shows a bolt while adhoc |
| **Refresh artist** / **Refresh all artists** | Re-ingest from origin for one / all Artists |
| **Fill now** | Metered override: fill one Intent to its full device budget |
| **Fill all** | Metered override: fill every Intent to its full device budget (same lift as Fill now, applied to all Intents for one pass) |
| **Sync** | Exchange Event logs with reachable trusted Peers (+ maintenance nudge). Not “reload UI” |

### Annotate kit

Shared control set wherever a surface’s job includes annotate:

**Rate**, **Tag**, **Reject** (confirm-click × → 💥), **Un-reject** (when the Release is Rejected).

Surface-specific (not in the kit): Playlog cover hover ▶ (Play intent on the row) / ◀ (Previous on past rows) / ⏸ + touch/Shell row swipe; Play intent on Intent cover hover + touch/Shell right-swipe; Drop from sequence on Playlog upcoming / Intent Shared sequence; Queue / Bring to front; Player transport verbs; Catalog Rejected filter chip.

### Shell swipe map

Axis: **left** = remove (Drop / Reject); **right** = play / progress / queue. Every swipe **arms** a confirm chip (tap to commit); destructive lefts need a second tap after the chip flips to 💥. Shared host: `apps/shell/lib/shared/swipe_actions.dart`.

| Surface | Left | Right |
|---------|------|-------|
| Playlog upcoming | Drop | Play intent if local, else Enqueue |
| Playlog seq 0 (Current) | Reject (advances, same as Player) | Mark played |
| Playlog past | Reject | ⇄ Focus if filter mismatch; else Previous if local, else Enqueue |
| Intent grid (cards) | — | Play intent |
| Intent Shared sequence | Drop | Bring to front (+ ↑ cover) |
| Catalog artist | — | Play artist if local, else Enqueue artist |
| Catalog release | Reject | Queue popup |
| Cache mix row | Reject | — |
| Player title + annotate (not cover / seek) | Reject | Mark played |

## Surface × action matrix

| Action | Player | Playlog | Catalog | Intents | Cache | Activity | Peers |
|--------|--------|---------|---------|---------|-------|----------|-------|
| Rate | yes | yes | yes | — | — | — | — |
| Tag | yes | yes | yes | — | — | — | — |
| Reject (confirm) | yes | yes (if not Rejected) | yes (if not Rejected) | — | — | — | — |
| Un-reject | no | yes (if Rejected) | yes (if Rejected) | — | — | — | — |
| Play intent (row ▶) / Pause | — | yes | — | — | — | — | — |
| Previous (past row ◀) / ⇄ Focus (non-matching past) | — | yes (Played / Skipped rows) | — | — | — | — | — |
| Drop from sequence | — | yes (upcoming) | — | yes (Shared sequence) | — | — | — |
| Queue (front / back) | — | — | yes (if not Rejected) | — | — | — | — |
| Bring to front (same Intent) | — | — | — | yes (Shared sequence; Shell) | — | — | — |
| Play artist / Enqueue artist (artist cover) | — | — | yes (Shell) | — | — | — | — |
| Play / Pause / Stop / Skip / Mark played / Seek | yes | — | — | — | — | — | — |
| Focus intent | — | yes (Intent select) | — | — | — | — | — |
| Play intent | — | yes (filter-row ▶) | — | yes (cover hover) | — | — | — |
| Regenerate sequence | — | — | — | yes | — | — | — |
| Fill now | — | — | — | yes | — | — | — |
| Fill all | — | — | — | yes | yes | — | — |
| Refresh artist(s) | — | — | yes | — | — | — | — |
| Metered toggle | — | — | — | — | yes | — | — |
| Sync | — | — | — | — | — | — | yes |
| Pair / Unpair | — | — | — | — | — | — | yes |

Intent create/edit/delete and device-hours assign are Intent-surface management, not annotate.

## Soft / Hard Rejected visibility

Catalog state is a single **Reject** flag (Event-backed). Soft / Hard are UI visibility only (`CONTEXT.md`).

| Kind | Rule | Mute hard (default) | Include | Only rejected | Playlog in-window |
|------|------|---------------------|---------|----------------|-------------------|
| **Soft Rejected** | Rejected and Reject Event author time younger than 5 minutes | Shown, muted | Shown | Shown | `✕` + size |
| **Hard Rejected** | Rejected and older than 5 minutes | Hidden | Shown | Shown | `✕` (no size) when still in window |
| Not Rejected | — | Shown | Shown | Hidden | normal Cache glyphs (`✓` / `←` / `⋮ pending` / `! failed` with error tooltip / `» later`) |

- Catalog Rejected filter chip (text-style ♲, bold when include/only) cycles mute hard → include → only rejected → mute hard. Playlog has no Rejected filter; Soft/Hard appear only when the row is still in the Focused Sequence / past / previous cushion window.
- File byte deletion waits until Soft → Hard (5 minutes from Reject author time). Un-reject during Soft may still find local bytes; after Hard, Un-reject does not restore bytes (ADR-0003).
- Playlog previous-File cushion (local-only, same 5 minutes) keeps the immediate previous Release’s bytes for ◀; it is not Soft Reject.
- Player: Reject only (confirm-click) and advances to the next Release. Recovery via Catalog or Playlog Un-reject (lists do not auto-advance).

## Backend ↔ UI

```mermaid
flowchart LR
  UI[Companion surfaces]
  Store[ViewSnapshotStore]
  API[FastAPI REST]
  SSE[View notices SSE]
  Agent[DeviceAgent]
  Journal[CatalogJournal]
  UI -->|mutate| API --> Agent
  Agent --> Journal
  Agent --> SSE --> Store
  API -->|section snapshots| Store
  Store -->|refresh fetch apply| UI
  Store -->|view paint| UI
```

- **Mutations and reads (companion only)**: HTTP REST (`/api/*`) on the **UI listener**. The companion never consumes the Event log and never re-folds Events into a second Catalog; CatalogJournal / projection stay Device-side. **ViewSnapshotStore** is the companion subscribe hub for confirmed section snapshots + pending overlays and the sole owner of merged view paint signals (`CONTEXT.md`). The product Shell does **not** reimplement this listener/store contract — it uses the **Device core API** (`CONTEXT.md`). Companion paint helpers are not a portable SDK for Flutter.
- **Shell (Device core API)**: Flutter surfaces paint from **ShellViewHub** — last-applied Device-owned section DTOs, pending `(section, entityId, verb)`, soft (Device section-id notices) vs hard (successful Shell mutations) apply, Cache patch — fed by Device core snapshot invokes and coalesced section-id push from the same ViewNoticeBus spine. The companion **ViewSnapshotStore** remains browser-only (UI listener + SSE); the Shell never uses it.
- **Catalog freshness**: coalesced **View notices** (`GET /api/view-notices`) with section ids `mixes`, `playlog`, `intents`, `peers`, `cache`, `activity`, `pairing_session`, `player`. Local append and foreign ingest both mark Catalog sections; Activity notes, pairing-session transitions, and Player transport mark their sections. Notices enter ViewSnapshotStore as **soft** refresh; refresh handlers refetch and call `applySection` with required strength — they do not touch the DOM.
- **Mutations**: after a successful write, affected sections enter ViewSnapshotStore as **hard** refresh; refresh handlers again fetch + `applySection` only. Surfaces paint from the resulting merged `view` events.
- **Peer path**: Peer Sync / ingest → Catalog apply → View notices → store soft refetch (same notice bus as local writes). Sync notes also mark `activity`.

## Reactivity rules

1. **ViewSnapshotStore** holds confirmed state (last-fetched REST section DTOs), a pending overlay keyed `(section, entityId, verb)`, and soft/hard refresh intake. It publishes two event kinds: **`refresh`** (`{ type: "refresh", section, mode: "soft" | "hard" }`) and **`view`** (`{ type: "view", cause: "pending" | "replaceSoft" | "replaceHard" | "patch", section, view, entityId? }`). `applySection(section, snapshot, { strength: "soft" | "hard" })` is required — no silent default — and publishes `cause: "replaceSoft"` or `cause: "replaceHard"` after clearing that section’s pending. `setPending` / `dropPending` publish `cause: "pending"`; `patchSection` publishes `cause: "patch"` and does **not** clear pending. Surfaces **subscribe by section** (optional entity key). DeviceAgent / ViewNoticeBus remain the Device invalidation seam. Catalog Rejected filter, name filters, expanded Intent rows, and similar session UI toggles stay outside the store (Intent expand/collapse is session-local; the Intents table still paints from the merged intents view). Fetch coalescing stays in the companion adapter (not in the store).
2. **Refresh = fetch/apply only.** Soft refresh (view notices; SSE connect/reconnect multi-section refresh) and hard refresh (user mutations: annotate, Drop, Queue, Intent/playback verbs, Fill, pair complete, and other post-mutation paths) both enqueue store intake; handlers coalesce, refetch, then `applySection` / `patchSection` — **no DOM in the fetch path**. Remounting session chrome after a filter/form toggle may still force a hard refresh against already-held view state; that is not a parallel notice/mutation path.
3. **View = paint.** Every view-notice section (`mixes`, `playlog`, `intents`, `peers`, `cache`, `activity`, `pairing_session`, `player`) paints from the store’s merged confirmed+pending view after apply/patch — not from the raw fetch payload. One `view` subscriber per section owns all DOM for that section via `paint*(mergedView, { mode: "full" | "pendingOnly" })`. Cause → mode map: `pending` → `pendingOnly`; `replaceHard` → `full`; `replaceSoft` + `focusInside` → `pendingOnly`, else `full`; `patch` → `full` (Cache section paint from the patched merged view, including Playlog download cells from that Cache snapshot as today). `pending` never full-remounts. Soft+focus preserves editors via `pendingOnly`; hard replace always full-paints even when focused.
4. **Pending overlay**: Rate / Reject / Un-reject / Drop (and similar immediate echoes) set pending on the store; chrome (grey Rate stars, muted Reject row, Drop greying, play/pause flip) appears **only** from `cause: "pending"` → `pendingOnly` paint. There is no parallel mark/reconcile / imperative pending-class path. Pending for a section is **cleared when that section’s confirmed snapshot is applied** (`applySection`). On write HTTP failure, **drop** that pending entry (repaint from the store) and show the usual `#player-notice` error — no confirmed-snapshot rollback.
5. **Section patch**: throttled origin Cache progress merges into confirmed Cache via store `patchSection` (`cause: "patch"`) and paints Cache / Playlog download cells from that merged Cache view. Patch does **not** clear pending. Download start/end (and other full remount cases) still use section replace / soft-or-hard refresh. Patch and replace share one confirmed-state owner.
6. **Non-Catalog pending** must be API-visible if the UI shows it. Reject no longer uses a pre-commit undo buffer; Soft/Hard use Reject author time on Catalog/API snapshots. Reject Catalog maintenance is Sequence fillup + async Cache fill (same shape as Skip / Mark played), so the Reject POST is not blocked on origin downloads.
7. **Activity**, **pairing session**, and **Player** are notice-driven (pairing may keep a short poll only while `pending_confirm` waits on the other device). Player seekbar position ticks locally between notices; natural end-of-Release is watched on the agent while playing. Activity notices refresh Activity only — never Cache. Player shell layout chrome (viewport fold / CSS vars) stays outside ViewSnapshotStore.
8. **Action outcome feedback** (errors, validation, notable successes) uses the player overlay (`#player-notice`, 5s); View notices remain observe-only section ids (no pushed Catalog payloads). Pairing session choreography tips stay in `#pair-session-hint`.
9. **Shell reactivity**: rules 1–7 historically described the companion **ViewSnapshotStore** (removed). The packaged Shell applies the same vocabulary (sections, soft/hard, pending overlay, Cache patch, notice-driven Activity / pairing session / Player) through **ShellViewHub** over the **Device core API**. Seekbar ticks and session UI toggles stay Shell-local, outside the hub. See `CONTEXT.md` (**ShellViewHub**).

## Out of product UI

Not user verbs in this contract (APIs may still exist until an implementation pass removes or hides them):

- Standing **Fill** re-kick without override as a primary button — prefer Metered autofill, **Fill all**, and per-Intent **Fill now**
- Explicit **Reload UI** — section refetch is automatic; Sync is not reload
- Pending **Skip** chrome — there is no pending Skip delay; soft Skip seeks in-Release, hard Skip is immediate sticky Skipped, and Previous is the undo (ADR-0017)
- **Set current Release** as a core Cache verb — not part of the Cache job

## Mesh proof

Proof across Devices lives in `crates/tunebag-core/tests/mesh_two_bag.rs` and `crates/tunebag-core/tests/peer_wire_two_bag.rs` (Rust↔Rust bags over in-process and loopback HTTPS Peer wire).

## Gaps vs current code

Truth for product semantics is this doc + `CONTEXT.md` + ADR-0007. Remaining companion gaps after Intent verbs / Fill cleanup (ui-actions 05) and the shell restructure are tracked in follow-up work; About concepts live on `/about`.

Playhead Events commit on pause / stop (with position) / seek / skip / track-or-release boundary, when playback supervision sees natural **end of Release** (Last heard + Played), plus a mid-play Shell heartbeat (default **15 minutes**). Play/resume flushes prior playhead to peers without rewriting an equal-position Event. Auto-resume uses the Catalog Playhead only when it is ≤**10 minutes** old; older positions become `bookmark_seconds` (Play starts at 0). Exception: resume from Listening mode `paused` (`resumeListening`) has no age gate and starts at the paused Playhead. When Catalog playhead is already at Release end, Play starts at 0. Heartbeat ticks must **not** rebuild Catalog / Playlog and must **not** drive Sync / Activity chatter (peers flush on boundaries, threshold Events, or manual Sync). Activity notices refresh Activity only — never Cache. Cache invalidates on intent/assignment/sequence changes (pending/loading/cached/failed overview) and on download start/end plus throttled origin progress; the companion coalesces overlapping Cache refetches so the newest snapshot wins. Peer copies flip status only (no byte progress bar). Throttled origin progress marks `cache` only: the companion refetches Cache into ViewSnapshotStore (`patchSection`) and patches Playlog download cells from that confirmed Cache snapshot (no full `/api/playlog` rebuild). Download start/end mark `cache` and `playlog` so Playlog remounts status/playable via section replace. Playlog also full-refetches on `player` and explicit `playlog` / Catalog-driven notices.

Follow-up implementation should close the remaining gaps against this contract.
