Status: ready-for-agent

# Shell dogfood — daily-driver reliability after alpha

## Problem Statement

The packaged Flutter Shell is past the packaging cliff (native-client mostly resolved) and past ShellViewHub beta (live section freshness + UI-ACTIONS verbs on Playlog / Player / Peers / Cache / Activity / Catalog / Intents). The alpha UI is usable but unfinished visually. The product risk is no longer “can listeners open a Shell?” — it is whether they *keep* using it as the player and packer. A design or companion-chrome parity pass before sticky real use will polish the wrong surfaces. Agents also lack a single tracker that says what is **now** versus deferred.

## Solution

**macOS stickiness on Rust is done** (ticket 08 green + flip; ticket 01 ~1 week dogfood, gates fine as of 2026-12-13). **Current Android focus:** unified peer-online `connectedDevice` FGS (ticket 13; supersedes fill-only 12) for inbound nudges + fill on unmetered Wi‑Fi without playback. Ticket 11 NSD human smoke can finish in parallel; then multi-device pack smoke (ticket 02). File blocking friction as narrow scratch issues — not a broad UI cleanup epic. Promote deferred companion interaction density **one pain at a time** only when dogfood names it (none named after the sticky week). Keep design redesign, full chrome parity, LATER.md packing features, *complete* Rust Device port beyond the green slice, and iOS **App Store** ship explicitly later (Restricted dogfood IPA on `v*` is unparked — native-client 14). Integrate hygiene stays on `integrate/shell-view-hub` until that branch is closed.

## User Stories

1. As a listener, I want the macOS Shell to survive daily Playlog listening (play / skip / seek / album advance), so that Tunebag can replace my previous player for real sessions.
2. As a listener, I want Rate / Tag / Reject / Drop from Playlog to stay trustworthy while I listen, so that curation does not force a companion fallback.
3. As a listener, I want Cache fill under Metered and Fill now / Fill all to complete without mysterious stalls, so that the bag packs for the train.
4. As a listener with a second Device, I want pair / Sync / peer-preferred fill to work on a real bag, so that packing across devices is the differentiator—not a prettier list.
5. As a listener on Android full SKU, I want install → pair → fill → play to smoke clean against a laptop Peer, so that the phone path is real.
6. As a listener when origin is gated or a Peer is missing, I want “waiting for Peer” / empty-bag chrome to be understandable, so that I do not think the app is broken.
7. As a listener, I want interaction-density chrome (Playlog cache cells, Queue affordances, Player space) only when daily use hurts without it, so that we do not ship parity-for-parity.
8. As a developer, I want blocking dogfood bugs filed as one-acceptance scratch issues, so that agents fix surgically instead of opening a design epic.
9. As a developer, I want design redesign, full companion gesture parity, LATER.md features, complete Rust Device port beyond the green slice, and iOS store ship parked, so that focus does not leak.
10. As an agent author, I want this tracker as the current-focus pointer, so that new work starts from dogfood reliability—not polish or platforms.

## Implementation Decisions

- **Product bar (now):** sticky daily-driver loop on Shell — reliability over aesthetics — **on Rust** after ticket 08.
- **Order:** (1) Rust green slice + two-bag desktop proof + macOS flip (ticket 08, [ADR-0014](../../docs/adr/0014-rust-device-core-shell-host.md)); (2) macOS daily listen + pack verbs on Rust (ticket 01); (3) Android full SKU hosts same crate (ticket 07 — Chaquopy parked as 06 `wontfix`); (4) **platform NSD** mDNS for Rust macOS + Android (ticket 11, Python wire parity); (5) fill-only Android FGS (ticket 12, superseded); (6) **Android peer-online** `connectedDevice` FGS (ticket 13); (7) multi-device pack smoke (ticket 02); (8) one density chrome item or one LATER packing feature after ~1 week sticky use — whichever dogfood hurt more.
- **Green slice:** fresh install → pair → Sync → peer fill → play + notices + Rate/Tag/Reject/Drop/play signals; empty Catalog at bootstrap (Sync from Peer); Python Peer interop required; origin download and thin Catalog/Intents/Artist verbs later.
- **Bug process:** dogfood → `.scratch/<feature>/issues/` with one acceptance; prefer existing feature dirs (playback, cache-fill, peers, shell-view-hub paint) when the bug belongs there; use this tracker for focus gates and cross-cutting friction lists.
- **No broad “UI cleanup” epic.** Visual identity redesign is out.
- **Deferred chrome candidates** (promote only when named by dogfood): Playlog Cache progress cells; Queue front/back affordances; Player fold / first-viewport space. Not companion hover/swipe parity as a bundle.
- **Explicitly later:** pretty UI; full companion chrome parity; `docs/LATER.md` (search, library import, OR tags, relay, web player); *complete* Rust Device port beyond ticket 08; iOS App Store / TestFlight store pipeline; Android **restricted** SKU APK smoke (store `origin_fetch` off); retiring `tunebag serve` as a dev tool; reviving Chaquopy as product phone core.
- **iOS:** native-client ticket 14 dogfood Restricted IPA on `v*` is unparked (`ready-for-human` device smoke); App Store ship still later.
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
- Complete Rust Device port beyond ticket 08 green slice, or iOS xcframework ship.
- Closing or rewriting the development companion / UI listener.

## Further Notes

- Settled after alpha Shell + ShellViewHub beta: polish is not next; sticky listen + pack is.
- Tracker: `.scratch/shell-dogfood/` (this spec + issues 01–03, 06–14). **07** Android Rust host + **10** laptop peer smoke resolved 2026-12-13; **12** fill-only FGS superseded by **13** peer-online FGS; **14** fill kick on open / rediscovery / online (human smoke); **11** NSD human smoke parallel; then **02** multi-device pack loop.
- Predecessor: `.scratch/shell-view-hub/` (beta verbs/live freshness — implementation resolved; human acceptance of beta lives here as dogfood).
- Pivot 2026-12-08: Chaquopy Android host `wontfix` (06); Rust Shell host [ADR-0014](../../docs/adr/0014-rust-device-core-shell-host.md).
- Green-slice implementation spec: [`.scratch/rust-core-green-slice/spec.md`](../rust-core-green-slice/spec.md) (dogfood ticket 08).
