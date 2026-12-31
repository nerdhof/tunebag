# Product UI actions (Shell)

Interaction contract for the packaged **Flutter Shell** (Device core API + ShellViewHub). Domain nouns live in root `CONTEXT.md`. This doc is the surface jobs, verb labels, action matrix, and reactivity rules.

The **listener app is the Shell** (see `docs/adr/0013-flutter-shell-packaging.md`). It hosts Device core in-process and calls the **Device core API**. Verb labels and the matrix below are the **semantic** reference for Flutter surfaces; transport is **not** HTTP/SSE. Section freshness uses the **Device core API** plus **ShellViewHub** (`CONTEXT.md`).

**Mesh listening (ADR-0017):** **Focused Intent**, **Current Release**, and **Listening mode** (`playing` | `paused` | `stopped`) are Event-log state shared by every paired Device. The verb labels below follow `CONTEXT.md` (**Focus intent**, **Play intent**, Pause, Stop, Skip, Mark played, Previous) and are implemented by the **Rust Device core** + Shell. The former Python companion browser UI is **removed**.

Implementation may lag; see **Gaps vs current code** at the end.

## Surface jobs

| Surface | Job |
|---------|-----|
| **Player** | Transport + annotate the *now-playing* Release; title + annotate swipe: left Reject (confirm) / right Mark played (not cover / seek). Local mode: Play / Pause / Stop / Skip / Mark played / Seek. When another Peer is listening: **Play here** (takeover), Pause / Skip / Mark played **on peer** |
| **Playlog** | Global past (Played and Skipped, distinct chrome) + mesh **Current Release** at 0 (playing / paused / stopped, if any) + the **Focused Intent**'s full **Sequence** upcoming from +1 (not Assignment); Focus intent select + Play intent; cover ▶ / ◀ Previous (matching past) / Queue next (uncached matching past) / ⇄ Focus (non-matching past) / ⏸; upcoming `#` Drop (hover); row swipe (see Shell swipe map); Cache status glyphs |
| **Catalog** | Browse/filter full Catalog; manage Artists (ingest / Refresh / Refresh all / Delete artist); annotate any Release; artist cover ▶ (**Play artist** when a local File exists) / enqueue (**Enqueue artist**); release cover Queue (+ front/back + Intent popup); swipe map below |
| **Discover** | Platform artist name search (full SKU / `origin_fetch`); source toggles; Add into Catalog (disabled when already catalogued); paste artist URLs (full SKU); restricted SKU shows disabled / peer-dependent empty state |
| **Intents** | Create / Edit / Delete Intent; Edit hours (per-device hours, optional expiry, coverage text); Regenerate sequence; cover ▶ Play intent; card right-swipe → Play intent; Shared sequence Drop / Bring to front; Keep intent (adhoc); Fill now; Fill all |
| **Cache** | Inspect File completeness by Intent; Metered; Fill all; mix row left-swipe → Reject (confirm) |
| **Activity** | Observe local agent work (fills, syncs, cookie notes) — read-only; tap opens detail sheet (Copy payload) |
| **Peers** | Pair / Unpair (PIN / QR / SAS); Sync catalog; rename this device; music folder picker; Origin cookies (browser / file / clear); trusted-peer Online / Offline / No locator |
| **About** | Domain explanation — not an action surface (may be absent as a Shell tab) |

## Shell layout

Flutter Shell chrome (`apps/shell/lib/shell_scaffold.dart`):

1. **Breakpoint 840px** — below: bottom `NavigationBar` under the Player bar; at/above: left `NavigationRail` with Player bar on top of the body.
2. **Player bar** — always visible; cover | title + meta | seek + transport / annotate. No Focus intent select (that stays on Playlog). Remote-peer mode swaps local transport for takeover / on-peer verbs.
3. **Tabs** (order): Playlog (default) | Intents | Catalog | Discover | Cache | Peers | Activity. Icon + label on rail; icon-first on the bottom bar. Each tab owns its own scrollport and toolbar (Activity has no toolbar). Playlog toolbar: Focus intent select + Play intent ▶ / Pause; top of pane on wide layouts, bottom of the Playlog pane on narrow (above Player / bottom nav).

## Verb glossary

Canonical UI labels (tips / accessible names). Domain meaning in parentheses where useful.

| UI verb | Meaning |
|---------|---------|
| **Rate** | Set Rating 1–5 on a Release |
| **Tag** | Add/remove Tag on a Release |
| **Reject** | Confirm-click destructive (× → 💥): arm, then confirm → append Reject Event. On **Player**, also advances to the next Current (same settle as Skip / Mark played; no sticky Skipped / Played / Last heard) so decode leaves the rejected Release immediately |
| **Un-reject** | Clear Reject on a Rejected Release (lists only) |
| **Play** / **Pause** / **Stop** / **Skip** / **Mark played** / **Seek** | Player transport on the mesh **Current Release**; Playlog cover hover ▶ / ⏸ also Play / Pause; on touch, Playlog right-swipe arms a green ▶/◀/⏸ confirm chip (tap to Play / Pause). **Play** / resume sets Listening mode `playing` here (peers yield; Current unchanged). **Resume from mode `paused`** (Player ▶, OS ▶, a resuming Playlog ▶, or remote Play from a Peer) is `resumeListening`: it starts at the paused Playhead **however old it is** (at or past the Release end: 0:00) and never picks another Release. It refuses when there is no Current, the mode is not `paused`, the resuming Device has no local File, or no Intent can hold the Current. It resumes under the first of: the Intent that Device was already playing that Release from; the Focused Intent (whether or not it lists the Release); an Intent whose Sequence lists it. The browsed Intent is not passed separately. A refused local ▶ is soft (no error, nothing starts); remote Play reports the refusal to the caller. **Pause** = mode `paused`, keeps the Playhead. **Stop** = mode `stopped`, keeps Current, rewinds the Playhead to 0:00; it does not clear the Focused Intent or mark Played. **Mark played** = Last heard + Played, then advance. **Skip** (Player button and OS Next share one Shell path): soft-first — within the first 10s with a stale Playhead bookmark → seek to the bookmark; else next Album track; else +5 minutes on a Mix / last track when room remains; Device core chooses that target (`playerState.soft_skip_target_seconds`, ADR-0020); a second Skip within 3s (or when soft seek would pass the end) is the hard Skip = immediate sticky Skipped (no Last heard, not Played), then advance. Player Skip chip: green fill in the first 10s while a bookmark seek is available; default glyph is `>>` (`fast_forward`, tooltip “Seek track”); after a soft Skip the icon becomes `>|` (`skip_next`, tooltip “Skip release”) with a seekbar-primary highlight that fades over the 3s arm window, then reverts to `>>`. Both hard advances retire Current into Playlog past with its source Intent, run Sequence fillup on every Intent that listed it, then set the next Current from the **Focused Intent** (first complete local File pulled to the Sequence front; else Sequence[0] `stopped` with a not-local message; else no Current, `stopped`); they never wrap. Natural end of Release = Mark played. Auto-resume uses a Playhead only when it is ≤10 minutes old; older positions stay as a green seekbar bookmark (`bookmark_seconds`). Resume from mode `paused` is exempt from that age gate. Seekbar sections use `|` lines (mouseover uses `onSurface` for track highlight so past and current stay readable; green for a stale bookmark); hover on the bar highlights the section and turns its edges into `[` `]`; the title (or bookmark MM:SS) sits under the rail front-aligned (last track back-aligns only when too wide; no ellipsis); hovering the current album track or a Mix shows a normal-color seek MM:SS under the cursor; first click arms/highlights only on touch; with mouse-over already highlighting, the first click seeks; second click / post-arm: non-playing track → start, playing track → seek inside; a tap near the live playhead or bookmark snaps there |
| **Focus intent** | Set the mesh **Focused Intent** (Event log). Shows that Intent's full **Sequence** as Playlog upcoming on every paired Device. Does **not** change Current Release or Listening mode, does not start audio, and never asks peers to yield. **Playlog Intent select** commits Focus intent |
| **Play intent** | Make the Focused Intent's **Sequence** head the **Current Release** and play it on this Device (first complete local File pulled to the front; else Sequence[0] with mode `stopped` + a not-local message), then peer yield. **Playlog ▶** (beside the select) and **Intents cover ▶** (hover; touch right-swipe → green ▶/⏸ confirm) are Play intent. The Playlog toolbar shows ⏸ (Pause, same as Player Pause) while the browsed Intent is playing; the Intents **Play intent** always plays that Intent, never just pauses. When the mesh is **paused** on a Current that is the Focused Sequence head, the toolbar ▶ (and row ▶ on that Current) **resumes** the playhead instead of re-running Play intent. **Playlog row ▶** (upcoming or past) is otherwise Play intent on that Release: it moves to Focused Sequence[0], becomes Current, plays (yield). Replaces the old Switch to intent / Play now conflation: browsing an Intent (Focus) and playing it (Play intent) are separate verbs |
| **Previous** | Playlog **past** row ◀ when the Release **matches the browsed Intent's filter**. Clears sticky Played / Skipped, places the Release at Sequence[0] of the **browsed / Focused Intent**, parks the displaced mesh Current at Sequence[1] of the Intent that lists it, sets Current, mode `playing` from 0:00, peer yield (Focuses only if not already). Undo for Skip / Mark played. Needs a local File; refuses Rejected / unknown / non-past. Past rows that **fail** the browsed filter show **⇄ Focus intent** instead (source Intent, or another matching Intent) — Focus only, no play; after Focus the cover becomes ◀ or Queue next. Past without a local File and matching filter: **Queue next** on the browsed Intent (not source). The device-local previous-File cushion only keeps bytes briefly for decode |
| **Regenerate sequence** | Full rebuild of Sequence / assignments for one Intent (explicit new seed). Played / Skipped / Reject / Drop / Queue / artist delete / Intent edit use Sequence fillup instead — keep remaining queue order, append only if device hours need it. Un-reject does not touch the Sequence |
| **Drop from sequence** | Remove one Release from this Intent’s Sequence (trim + Sequence fillup); not Played / Skipped / Reject; skipped for that fillup’s draws so it is not immediately re-appended; may re-enter on a later fillup or Regenerate. After commit the row greys out until refresh. **Hover:** confirm-click (⊖ → 💥) on Playlog upcoming `#` and Intent Shared sequence `#`. **Touch Playlog / Shell:** left-swipe past threshold arms a red ⊖ chip (tap to Drop); swipe is preview only. **Shell Intents Shared sequence:** left-swipe Drop (confirm) as well. Not for the live current Release |
| **Queue** / **Queue at front** / **Queue at back** / **Bring to front** | Place a Release at the front or back of one matching Intent’s Sequence (move if already present; then Sequence fillup). Does not Focus intent, Play intent, or change Current / Listening mode. **Catalog:** right-swipe / cover opens Queue popup (front/back + Intent). **Intent sequence:** Bring to front = Queue at front on **this** Intent (↑ cover + right-swipe); refuse live Current. Not for Rejected or the live current Release of that Intent |
| **Play artist** / **Enqueue artist** | **Catalog artist cover:** create/replace a temporary **adhoc** Intent (artist filter, local 8h budget). ▶ when the artist has a complete local File → Play intent. Enqueue when none local → Focus intent only so the Current track finishes (fill may warm Releases); idle mesh (`stopped` / no Current) uses Play intent instead. At most one adhoc; deleted when Focus / Play intent moves elsewhere |
| **Keep intent** | **Intents** overflow on an adhoc card: clear `adhoc` so the Intent becomes durable (survives Focus leave). Filter line shows a bolt while adhoc |
| **Refresh artist** / **Refresh all artists** | Re-ingest from origin for one / all Artists (full SKU / `origin_fetch`) |
| **Delete artist** | Confirm dialog → sticky Artist delete (removes Artist + Releases; strips Intent `artist_ids`; deletes artistless Intents; Sequence fillup). Catalog artist ⋯ menu |
| **Create intent** / **Edit intent** / **Delete intent** | Intents toolbar ✚ and card ⋯ menu. Edit: name, tags, artists, platforms/sources, rating chances. Delete removes the Intent |
| **Edit hours** | Per-device hours + optional expires-in on an Intent (⋯ → Edit hours). Drives Assignment / Cache budget and coverage text; not Playlog upcoming length |
| **Search artists** / **Add artist** | **Discover**: name search across selected sources; Add ingests into Catalog. Paste URLs (Discover or Catalog ✚) on full SKU. Add disabled when the artist URL is already catalogued |
| **Play here** / **… on peer** | When another trusted Peer holds Listening mode `playing` / `paused`: **Play here** = takeover (`resumeListening` / play on this Device; core arms from the peer Playhead per ADR-0019). Pause / Skip / Mark played **on peer** call remote Peer RPCs. Local transport chrome is hidden in that mode |
| **Fill now** | Metered override: fill one Intent to its full device budget |
| **Fill all** | Metered override: fill every Intent to its full device budget (same lift as Fill now, applied to all Intents for one pass) |
| **Sync** | Exchange Event logs with reachable trusted Peers (+ maintenance nudge). Not “reload UI” |
| **Origin cookies** | Peers: set YouTube cookies from browser (desktop), cookie file, or Clear. Also launch-time `TUNEBAG_COOKIES*`. May replicate on the Event log (ADR-0016) |
| **Rename device** / **Music folder** | Peers: display name (disabled when `TUNEBAG_DEVICE_NAME` is set); pick `music_dir` (default bag/music; Android Shared app media option) |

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

| Action | Player | Playlog | Catalog | Discover | Intents | Cache | Activity | Peers |
|--------|--------|---------|---------|----------|---------|-------|----------|-------|
| Rate | yes | yes | yes | — | — | — | — | — |
| Tag | yes | yes | yes | — | — | — | — | — |
| Reject (confirm) | yes | yes (if not Rejected) | yes (if not Rejected) | — | — | yes (row) | — | — |
| Un-reject | no | yes (if Rejected) | yes (if Rejected) | — | — | — | — | — |
| Play intent (row ▶) / Pause | — | yes | — | — | — | — | — | — |
| Previous (past row ◀) / ⇄ Focus (non-matching past) | — | yes (Played / Skipped rows) | — | — | — | — | — | — |
| Drop from sequence | — | yes (upcoming) | — | — | yes (Shared sequence) | — | — | — |
| Queue (front / back) | — | — | yes (if not Rejected) | — | — | — | — | — |
| Bring to front (same Intent) | — | — | — | — | yes (Shared sequence) | — | — | — |
| Play artist / Enqueue artist | — | — | yes | — | — | — | — | — |
| Delete artist | — | — | yes | — | — | — | — | — |
| Refresh artist / Refresh all | — | — | yes | — | — | — | — | — |
| Search / Add artist | — | — | paste URLs | yes | — | — | — | — |
| Play / Pause / Stop / Skip / Mark played / Seek | yes (local) | — | — | — | — | — | — | — |
| Play here / … on peer | yes (remote) | — | — | — | — | — | — | — |
| Focus intent | — | yes (Intent select) | — | — | — | — | — | — |
| Play intent | — | yes (filter-row ▶) | — | — | yes (cover ▶) | — | — | — |
| Create / Edit / Delete intent | — | — | — | — | yes | — | — | — |
| Edit hours | — | — | — | — | yes | — | — | — |
| Keep intent | — | — | — | — | yes (adhoc) | — | — | — |
| Regenerate sequence | — | — | — | — | yes | — | — | — |
| Fill now | — | — | — | — | yes | — | — | — |
| Fill all | — | — | — | — | yes | yes | — | — |
| Metered toggle | — | — | — | — | — | yes | — | — |
| Sync | — | — | — | — | — | — | — | yes |
| Pair / Unpair | — | — | — | — | — | — | — | yes |
| Origin cookies | — | — | — | — | — | — | — | yes |
| Rename device / Music folder | — | — | — | — | — | — | — | yes |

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
  UI[Shell surfaces]
  Hub[ShellViewHub]
  Core[Device core API]
  Journal[Journal]
  Notices[ViewNoticeBus section ids]
  UI -->|mutate runPending / runMutation| Hub
  Hub -->|invoke| Core
  Core -->|append / SequenceCommitter| Journal
  Journal -->|mark| Notices
  Notices -->|soft refresh| Hub
  Hub -->|hard refresh after write| Core
  Core -->|section snapshots| Hub
  Hub -->|subscribe paint| UI
```

- **Shell (product path)**: Flutter surfaces paint from **ShellViewHub** — last-applied Device-owned section DTOs, pending `(section, entityId, verb)`, soft (Device section-id notices) vs hard (successful Shell mutations) apply, Cache patch. Mutations go through hub `runMutation` / `runPending` → Device core invokes → Journal / SequenceCommitter. The Shell never folds Events and never uses HTTP/SSE. See `CONTEXT.md` (**ShellViewHub**, **Device core API**).
- **Catalog freshness**: coalesced section-id notices (`mixes`, `playlog`, `intents`, `peers`, `cache`, `activity`, `pairing_session`, `player`) from the ViewNoticeBus spine. Local append and foreign ingest both mark Catalog sections; Activity notes, pairing-session transitions, and Player transport mark theirs. Notices enter the hub as **soft** refresh; the hub refetches the section snapshot and `applySection` / `patchSection` — surfaces only paint from hub view events.
- **Mutations**: after a successful write, affected sections hard-refresh via the hub (shared lists in `mutation_sections.dart`); soft bus echoes for the same write coalesce with in-flight pulls. Surfaces paint from the resulting merged view.
- **Peer path**: Peer Sync / ingest → Catalog apply → section-id notices → hub soft refetch (same notice bus as local writes). Sync notes also mark `activity`.
- **Historical companion** (removed): ViewSnapshotStore over UI listener REST/SSE used the same soft/hard/pending vocabulary; do not reintroduce it.

## Reactivity rules

1. **ShellViewHub** holds confirmed state (last-pulled Device section DTOs), a pending overlay keyed `(section, entityId, verb)`, and soft/hard refresh intake. It publishes view events with cause `pending` | `replaceSoft` | `replaceHard` | `patch`. `applySection(section, snapshot, strength: soft|hard)` is required — no silent default — and clears that section’s pending. `setPending` / `dropPending` publish `pending`; `patchSection` publishes `patch` and does **not** clear pending. Surfaces **subscribe by section** (optional entity key). ViewNoticeBus remains the Device invalidation seam. Catalog Rejected filter, name filters, expanded Intent rows, and similar session UI toggles stay outside the hub. Fetch coalescing is per-section inside the hub.
2. **Refresh = fetch/apply only.** Soft refresh (section-id notices) and hard refresh (user mutations: annotate, Drop, Queue, Intent/playback verbs, Fill, pair complete, and other post-mutation paths) both enqueue hub intake; overlapping pulls coalesce (`hard` wins; one follow-up so a mutation never lands on a stale pull), then `applySection` / `patchSection`.
3. **View = paint.** Every notice section paints from the hub’s merged confirmed+pending view after apply/patch. Cause → paint mode: `pending` → `pendingOnly`; `replaceHard` → `full`; `replaceSoft` + focused editor → `pendingOnly`, else `full`; `patch` → `full`. Soft+focus preserves editors; hard replace always full-paints.
4. **Pending overlay**: Rate / Reject / Un-reject / Drop / Queue set pending; chrome appears only from `pending` → `pendingOnly`. Hard section apply clears that section’s pending; soft apply keeps Rate / Reject / Un-reject overlays (peer notices must not wipe an in-flight annotate) and clears Drop / Queue pending only when that entity left the snapshot. Annotate and sequence-edit mutations use `awaitRefresh: false` so the Future unlocks before a heavy `mixesSnapshot` / playlog pull. On invoke failure, **drop** that pending entry and surface the error — no confirmed-snapshot rollback.
5. **Section patch**: throttled origin Cache progress merges via `patchSection` and paints Cache / Playlog download cells from that merged Cache view. Patch does **not** clear pending. Download start/end still use section replace.
6. **Reject**: no pre-commit undo buffer; Soft/Hard use Reject author time on snapshots. Player / Playlog Current Reject uses `rejectAndContinue` (settle next Current; Soft keeps File bytes). Catalog / Cache / non-Current Playlog Reject uses `mixReject` (no advance). Skip / Mark played / Reject (`mixReject` and `rejectAndContinue`) defer Sequence fillup so the reply is not blocked; Soft→Hard File deletes stay on the Soft window sweep. Cache fill stays async either way.
7. **Activity**, **pairing session**, and **Player** are notice-driven. Player seekbar ticks stay Shell-local between notices. Activity notices refresh Activity only — never Cache.
8. **Action outcome feedback** uses the player notice overlay; View notices remain observe-only section ids (no pushed Catalog payloads).
9. Seekbar ticks and session UI toggles stay Shell-local, outside the hub. See `CONTEXT.md` (**ShellViewHub**).

## Out of product UI

Not user verbs in this contract (APIs may still exist until an implementation pass removes or hides them):

- Standing **Fill** re-kick without override as a primary button — prefer Metered autofill, **Fill all**, and per-Intent **Fill now**
- Explicit **Reload UI** — section refetch is automatic; Sync is not reload
- Pending **Skip** chrome — there is no pending Skip delay; soft Skip seeks in-Release, hard Skip is immediate sticky Skipped, and Previous is the undo (ADR-0017)
- **Set current Release** as a core Cache verb — not part of the Cache job

## Mesh proof

Proof across Devices lives in `crates/tunebag-core/tests/mesh_two_bag.rs` and `crates/tunebag-core/tests/peer_wire_two_bag.rs` (Rust↔Rust bags over in-process and loopback HTTPS Peer wire).

## Gaps vs current code

Truth for product semantics is this doc + `CONTEXT.md` + ADR-0007 / 0017 / 0019.

Known Shell gaps (docs match code; not invented UI):

- **Cache supply headline** — Device core `cacheSupplyHeadline` is fetched into `CacheController.headline` but no Cache widget paints it yet.
- **Cache presence** — Event-log holders drive fill preference; Shell Cache / Playlog glyphs show **local** File state only (no peer-held indicator chrome).
- **About** — not a Shell tab; domain copy lives in `CONTEXT.md` / root README.

Playhead Events commit on pause / stop (with position) / seek / skip / track-or-release boundary, when playback supervision sees natural **end of Release** (Last heard + Played), plus a mid-play Shell heartbeat (default **15 minutes**). Play/resume flushes prior playhead to peers without rewriting an equal-position Event. Auto-resume uses the Catalog Playhead only when it is ≤**10 minutes** old; older positions become `bookmark_seconds` (Play starts at 0). Exception: resume from Listening mode `paused` (`resumeListening`) has no age gate and starts at the paused Playhead. When Catalog playhead is already at Release end, Play starts at 0. Heartbeat ticks must **not** rebuild Catalog / Playlog and must **not** drive Sync / Activity chatter (peers flush on boundaries, threshold Events, or manual Sync). Activity notices refresh Activity only — never Cache. Cache invalidates on intent/assignment/sequence changes (pending/loading/cached/failed overview) and on download start/end plus throttled origin progress via hub `patchSection` / section replace. Peer copies flip status only (no byte progress bar).
