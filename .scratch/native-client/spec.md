Status: ready-for-human

# Native Shell (Flutter) multi-platform Device

## Problem Statement

Tunebag’s **packaged Flutter Shell** is the listener product UI (ADR-0013). `tunebag serve` and the browser **development companion** stay on a cleartext UI listener for hacking—not everyday installs. Listeners still need easy, efficient, store-or-sideload apps on macOS, Android, Linux, Windows, and iOS without Python or a browser tab; closing a browser must not define shipped listening, and headset / lock-screen / Bluetooth controls do not work with companion subprocess playback. Packaging must keep every install a full Device (identity, Event log, Catalog, Cache, Peer meet, Tunebag play signals) with a single shared UI codebase—not five forked clients.

## Solution

Ship a **Flutter Shell** per platform that hosts a headless **Device core** in-process. The Shell owns audio decode and OS media session (Now Playing, lock screen, Bluetooth). The core owns Catalog, Event log, Cache fill, pairing, Peer meet, and “what to play” (local File paths). Flutter invokes core through a stable **Device core API** (FFI / platform channel)—not HTTP/SSE. The **UI listener** (cleartext HTTP/SSE) is **companion + `tunebag serve` only** for development; the Shell is the default product UI. Full vs restricted distribution is one codebase with a Device capability `origin_fetch` (yt-dlp-backed origin on full SKUs; off on restricted stores). Python may sit under the core API until `tunebag-core` (Rust) and a more efficient downloader replace it; Flutter call sites stay the same. Near-term ship: macOS installable vertical slice, then Android full SKU, then restricted SKUs and other desktops, then core migration, then iOS.

## User Stories

1. As a listener, I want a drag-install macOS Tunebag app, so that I do not need Python, a venv, or a separate browser.
2. As a listener, I want an Android APK/AAB I can sideload or install from an open store, so that my phone is a real Tunebag Device.
3. As a listener, I want the same Catalog, Intents, and pairing model on phone and laptop, so that packing hours still works across Devices.
4. As a listener, I want every packaged install to be a full Device with identity and Event log, so that offline packing and Peer sync stay trustworthy.
5. As a listener, I want play, pause, skip, and seek from Bluetooth headsets and lock-screen controls, so that I can drive listening without opening the UI.
6. As a listener, I want Now Playing metadata (title, artist, artwork) on the OS surface, so that the system and headset UI show what is playing.
7. As a listener, I want closing the Shell window to leave audio and Cache fill running, so that the UI stays a remote control of the Device—not the Device itself.
8. As a listener, I want quitting the app to stop audio and the Device process cleanly, so that Tunebag does not linger forever by surprise.
9. As a listener, I want my existing `~/.tunebag/<name>/` bag to open in the packaged app, so that I do not lose Catalog or Cache when leaving `serve`.
10. As a listener, I want one primary Device name per install by default, so that everyday use is not multi-`serve` ceremony.
11. As a listener, I want Flutter to talk to Device core without a local HTTP server in the product path, so that the Shell is not glued together with the companion’s alpha shortcut.
12. As a developer, I want `tunebag serve` and the development companion UI to keep working, so that I can hack on the Python agent without a packaged Shell build.
13. As a listener, I want the first macOS build to cover Player, Playlog, Peers (pair/sync), and Cache status, so that I can listen and pair before every surface is ported.
14. As a listener, I want Catalog, Intents, Activity, and the remaining companion surfaces in the Shell, so that everyday listening does not depend on the development companion.
15. As a listener, I want Rate, Tag, Reject, Skip, Drop, and Queue semantics preserved from today’s product rules, so that multi-Device Catalog merge stays coherent.
16. As a listener, I want Playhead and Played/Last heard to keep coming from Tunebag’s player path, so that signals stay first-class Events.
17. As a listener, I want headset “next” to mean Tunebag Skip (including sticky delay rules), so that OS controls do not invent a second skip model.
18. As a listener, I want headset “previous” to use the previous-File cushion when available, so that ◀ behavior matches Playlog.
19. As a listener, I want natural end of a Release to auto-continue per existing rules, so that playback supervision stays consistent.
20. As a listener, I want this Device to ask Peers to yield on Play, so that only one Device is audible when Peers are reachable.
21. As a listener, I want Cache fill to prefer Peer File bytes over origin when possible, so that phone and laptop share work.
22. As a listener, I want a full SKU with origin fetch (yt-dlp) on desktop and open Android distribution, so that a lone Device can still pack a bag.
23. As a listener, I want a restricted store SKU without origin fetch, so that Play/App Store policy can be met without forking the product.
24. As a listener, I want restricted and full SKUs to share one codebase gated by `origin_fetch`, so that features do not diverge by store.
25. As a listener on a restricted SKU, I want Peer/USB fill and Catalog sync to keep working, so that the phone still packs when a full Peer is available.
26. As a listener, I want Metered and Fill now / Fill all to keep their meaning, so that mobile data stays predictable.
27. As a listener, I want LAN discovery and paste Locator pairing in the Shell, so that I can meet Peers without the browser companion.
28. As a listener, I want QR/PIN + SAS confirm pairing in the Shell, so that trust setup works on the phone screen.
29. As a developer, I want Device core API call sites stable when Python under the host is replaced by Rust, so that the Shell is not rewritten for `tunebag-core`.
30. As a developer, I want a later more efficient origin downloader under the same capability, so that yt-dlp is not a forever dependency.
31. As a listener, I want Linux and Windows installers after macOS/Android, so that other desktops get the same Shell.
32. As a listener, I want an iOS app after the core is slim enough, so that App Store Devices can join the bag (likely restricted SKU first).
33. As a listener, I want optional later independent Devices (full web player or CLI) without blocking the native Shell, so that those stay separate product bets.
34. As a developer, I want Shell / Device capability / core-vs-UI-listener vocabulary in CONTEXT and an ADR, so that agents do not re-litigate packaging.
35. As a developer, I want companion ViewSnapshotStore language updated so “future native client via UI listener” is no longer the Shell plan, so that docs match FFI core invoke.
36. As a listener, I want Cover art available to Now Playing and Playlog in the Shell, so that OS and in-app UI stay recognizable.
37. As a listener, I want Album timeline playhead and track advance to keep working when Flutter decodes Files, so that Albums are not Mix-only in the Shell.
38. As a listener, I want Soft/Hard Reject and confirm-click Reject preserved in Flutter surfaces as they land, so that undo windows stay honest.
39. As a listener, I want the Shell to surface “waiting for Peer” / origin-off clearly when Cache cannot fill, so that an empty bag is understandable.
40. As a developer, I want tests at the Device core API and capability seams—not Flutter widget trees or Python private helpers—so that packaging stays refactor-safe.
41. As a listener, I want auto-update or store updates later without changing Device identity, so that upgrades do not unpair me.
42. As a developer, I want Foobar/Vanilla intent-folder consumers to remain optional later work, so that the Shell player stays the signal source for v1 native.

## Implementation Decisions

- **Shell** is the OS-packaged Flutter app process: UI, audio decode, OS media session, and the native Device core host. It is not a Peer role and not a thin remote to another machine’s agent.
- **Device capability** flags (at least `origin_fetch`, and OS-visible media controls as a Shell port concern) gate SKU and UI affordances. Restricted store builds set `origin_fetch` off; full builds set it on. Not separate products.
- **Device core API** is the primary Shell↔domain seam: verbs and observations aligned with today’s companion jobs (play/pause/skip/seek, playlog, peers, cache, rate/tag/reject as surfaces land), delivered in-process via FFI/platform channel. Product Shell does not use the UI listener.
- **UI listener** (cleartext HTTP/SSE) is **companion + `tunebag serve` only** for development (ADR-0013). The packaged Shell is the default product UI; listeners do not use the UI listener.
- A **thin native core host** inside the Flutter process may execute today’s Python domain under the Device core API for Phase 1–2. Replacing that host’s backend with `tunebag-core` (Rust) plus a more efficient origin downloader must not change Flutter call sites.
- **Playback split:** Flutter owns decode and `audio_service`-class OS media session; core owns Assignment/Cache paths, sequence policy, Event append for playhead/Played/Skipped, and peer yield-on-play requests. Closing the window must not stop decode or tear down core; app quit does.
- OS media command mapping is fixed in product terms: Play/Pause → core play/pause; Next → Skip; Previous → previous-File cushion / replay rules; Seek → Release timeline playhead.
- **SubprocessPlayer** (ffplay/afplay) remains acceptable only for `tunebag serve` / companion-era agent playback—not the packaged Shell path.
- Data directory stays `~/.tunebag/<device_name>/` for v1 (SQLite bag, blobs, covers, TLS material). One primary Device identity per install by default.
- First installable vertical slice: Player + Playlog + Peers (pair/sync) + Cache status on macOS with full `origin_fetch`. Android full SKU next with MediaSession + Bluetooth. Restricted SKUs when submitting to restricted stores. Linux/Windows after. iOS after core slim-down.
- Peer meet, mTLS Peer listener, and Cache file share stay as ADR-0011; Shell does not speak to Peer listeners.
- CONTEXT.md must gain Shell and Device capability; UI listener / “native clients via UI listener” wording must be updated so Shell uses Device core API; companion remains interim. Packaging ADR records Flutter Shell, playback split, FFI core host, dual SKU, and Python-under-host interim.
- Later optional Devices (web player, CLI) are independent installs, not a forever webview around the old companion inside the Shell.

## Testing Decisions

- Prefer external behavior at the fewest seams. Good tests assert Device-visible outcomes (Catalog/Events, Cache presence, capability gating, playhead/Played/Skip commits, Shell lifecycle), not Flutter widget trees or Python private functions.
- **Primary seam — Device core API:** drive play/pause/skip, path handoff, playlog/peers/cache observations, and signal reports through the core API façade (with a test double or in-process host).
- **Capability seam — `origin_fetch`:** full vs off changes whether origin fetch is attempted; Peer fill and Catalog sync still work when off.
- **Playback split seam:** core supplies playable local paths and accepts reported playhead/Played/Skip; decode implementation is swappable behind the Shell media port.
- **Shell lifecycle seam:** window-close leaves core+audio alive; quit stops them.
- **UI listener seam (companion only):** existing companion/API tests remain until companion retirement; not required for Shell acceptance.
- Prior art: agent tests that inject `AudioPlayer`, discovery, and Peer handles; UI-ACTIONS / view-notice contracts for verb meaning; ADR-0011 peer fill tests for Cache supply. Extend that style to the core API façade rather than inventing HTTP-based Shell tests.

## Out of Scope

- Rewriting the companion as the long-term multi-platform UI or packaging it in a product webview Shell.
- Tauri (or any WebView) as the product UI toolkit.
- Implementing `tunebag-core` Rust port and the efficient origin downloader in the first macOS/Android slices (API must allow them later).
- Restricted store submission work before a full SKU exists.
- iOS App Store ship in Phase 1–2.
- USB file transport, cross-network relay, Foobar/Vanilla signal adapters.
- Per-OS duplicate UI toolkits (SwiftUI + Compose forks) for the product Shell.
- Changing Event log merge rules, pairing SAS model, or Peer mTLS design except where Shell UX must call existing verbs.

## Further Notes

- Grill settlements live in the packaging plan; this spec is the durable product contract for tickets.
- Tracker: `.scratch/native-client/` (spec + `issues/01`–`16`). Tickets 01–13 and 15–16 integrated on `integrate/native-client`; 14 scaffold integrated but `ready-for-human`. Remaining acceptances are human install smoke (DMG, APK, iOS device).
- Dual SKU must stay capability flags—never a second app with divergent features.
- Empty-bag UX on restricted SKU without Peer is expected; do not “fix” by silently re-enabling origin.
