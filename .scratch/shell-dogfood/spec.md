Status: ready-for-human

# Shell dogfood — daily-driver reliability after alpha

## Problem Statement

The packaged Flutter Shell is past the packaging cliff (native-client mostly resolved) and past ShellViewHub beta (live section freshness + UI-ACTIONS verbs on Playlog / Player / Peers / Cache / Activity / Catalog / Intents). The alpha UI is usable but unfinished visually. The product risk is no longer “can listeners open a Shell?” — it is whether they *keep* using it as the player and packer. A design or companion-chrome parity pass before sticky real use will polish the wrong surfaces. Agents also lack a single tracker that says what is **now** versus deferred.

## Solution

Treat **dogfood reliability of the daily listen + pack loop** as the current product focus. Human dogfood on macOS Shell first; file blocking friction as narrow scratch issues (playback, fill, peers, hub paint) — not a broad UI cleanup epic. When single-device listen is sticky, smoke the multi-device pack loop (Android full SKU + pairing / Sync / empty-bag clarity). Promote deferred companion interaction density **one pain at a time** only when dogfood names it. Keep design redesign, full chrome parity, LATER.md packing features, full Rust core, and iOS App Store ship explicitly later. Integrate hygiene stays on `integrate/shell-view-hub` until that branch is closed.

## User Stories

1. As a listener, I want the macOS Shell to survive daily Playlog listening (play / skip / seek / album advance), so that Tunebag can replace my previous player for real sessions.
2. As a listener, I want Rate / Tag / Reject / Drop from Playlog to stay trustworthy while I listen, so that curation does not force a companion fallback.
3. As a listener, I want Cache fill under Metered and Fill now / Fill all to complete without mysterious stalls, so that the bag packs for the train.
4. As a listener with a second Device, I want pair / Sync / peer-preferred fill to work on a real bag, so that packing across devices is the differentiator—not a prettier list.
5. As a listener on Android full SKU, I want install → pair → fill → play to smoke clean against a laptop Peer, so that the phone path is real.
6. As a listener when origin is gated or a Peer is missing, I want “waiting for Peer” / empty-bag chrome to be understandable, so that I do not think the app is broken.
7. As a listener, I want interaction-density chrome (Playlog cache cells, Queue affordances, Player space) only when daily use hurts without it, so that we do not ship parity-for-parity.
8. As a developer, I want blocking dogfood bugs filed as one-acceptance scratch issues, so that agents fix surgically instead of opening a design epic.
9. As a developer, I want design redesign, full companion gesture parity, LATER.md features, full tunebag-core Rust, and iOS store ship parked, so that focus does not leak.
10. As an agent author, I want this tracker as the current-focus pointer, so that new work starts from dogfood reliability—not polish or platforms.

## Implementation Decisions

- **Product bar (now):** sticky daily-driver loop on Shell already shipped — reliability over aesthetics.
- **Order:** (1) macOS daily listen + pack verbs; (2) multi-device pack smoke on an **Android Rust Device core** host (ticket 07 — Chaquopy full-Domain embed parked as 06 `wontfix` after `pydantic-core` / native-wheel wall); (3) one density chrome item or one LATER packing feature after ~1 week sticky use — whichever dogfood hurt more.
- **Bug process:** dogfood → `.scratch/<feature>/issues/` with one acceptance; prefer existing feature dirs (playback, cache-fill, peers, shell-view-hub paint) when the bug belongs there; use this tracker for focus gates and cross-cutting friction lists.
- **No broad “UI cleanup” epic.** Visual identity redesign is out.
- **Deferred chrome candidates** (promote only when named by dogfood): Playlog Cache progress cells; Queue front/back affordances; Player fold / first-viewport space. Not companion hover/swipe parity as a bundle.
- **Explicitly later:** pretty UI; full companion chrome parity; `docs/LATER.md` (search, library import, OR tags, relay, web player); *complete* desktop Python→Rust cutover beyond what Android 07 needs; iOS App Store; retiring `tunebag serve` as a dev tool; reviving Chaquopy as product phone core.
- **iOS:** native-client ticket 14 stays `ready-for-human` stub — not this focus.
- **Branch hygiene:** keep integrating Shell fixes on `integrate/shell-view-hub` until that branch is closed; no parallel design-system track.
- **Docs:** `docs/LATER.md` carries a short **Now** pointer here; `AGENTS.md` points at this tracker for current product focus.

## Testing Decisions

- Acceptance for focus gates is **human dogfood / install smoke**, not widget e2e as merge gate.
- Surgical bug tickets keep existing seams (Device core API, ShellViewHub fake client, Cache fill ports, Peer meet tests).
- Android multi-device gate: real bag install smoke (pair, Sync, fill, play)—`pytest` packaging contracts do not replace it.
- Do not invent Flutter golden/design tests for this focus.

## Out of Scope

- Visual redesign / brand identity pass as the main track.
- Full companion chrome parity (hover Queue halves, swipe chips, sticky −2, player soft-fold) as a bundle.
- Implementing LATER.md features under this tracker.
- Full Rust Device port or iOS xcframework ship.
- Closing or rewriting the development companion / UI listener.

## Further Notes

- Settled after alpha Shell + ShellViewHub beta: polish is not next; sticky listen + pack is.
- Tracker: `.scratch/shell-dogfood/` (this spec + issues 01–03).
- Predecessor: `.scratch/shell-view-hub/` (beta verbs/live freshness — implementation resolved; human acceptance of beta lives here as dogfood).
