Status: resolved

# Rust Device core green slice — packaged Shell host

## Problem Statement

The packaged Flutter Shell needs an in-process Device core on every platform. Full-Domain CPython-on-Android (Chaquopy) failed on native wheels, so the phone has no host. Desktop still embeds Python under the Device core API; an AFK `tunebag-core` slice only covers read-only snapshots on an existing bag. Listeners cannot dogfood a Rust-backed daily driver or a sideloadable Android Peer, and multi-device pack smoke stays blocked. Continuing Python packaging on Android is the wrong project; shipping without Peer interop or listen/annotate verbs would fake stickiness.

## Solution

Extend **`tunebag-core` (Rust)** behind the existing **Device core API** so a fresh Shell install can **bootstrap → pair → Sync → peer Cache fill → Playlog listen** with **section notices** and **Rate / Tag / Reject / Un-reject / Drop** (plus Shell play signals). Prove on **two desktop bags** with **Python Peer interop** required, then flip the macOS daily-driver default to Rust (Python remains a desktop escape hatch). Android hosts the same crate later (shell-dogfood 07); this spec is the shared green slice ([ADR-0014](../../docs/adr/0014-rust-device-core-shell-host.md)). Empty Catalog at first boot; Intents and Releases arrive via Sync. Origin download and thin Catalog/Intents/Artist surfaces stay later.

## User Stories

1. As a listener, I want a fresh Shell install to create Device identity and an empty Event bag without a seeded sqlite copy, so that the phone and a new laptop bag join the mesh the same way Peers already do.
2. As a listener, I want first boot to leave Catalog empty (no Explore Intent seed in Rust yet), so that Sync from a paired Peer supplies Intents and Releases.
3. As a listener, I want PIN / QR offer, join, and SAS confirm pairing on a Rust-backed Shell, so that trust is established without the companion.
4. As a listener, I want pairing to append the same trust Events Python Devices understand, so that a Python Peer and a Rust Shell can pair with each other.
5. As a listener, I want LAN discovery and Locator hints to refresh after meet the way today’s Devices do, so that rediscovery does not invent a second trust model.
6. As a listener, I want Peer meet over mTLS with cert pin (ADR-0011), so that Event pull and File share stay on the same wire as Python.
7. As a listener, I want Sync catalog (Event exchange) from the Peers surface, so that Catalog converges across Devices.
8. As a listener, I want Cache fill to pull File bytes from a live Peer before origin, so that packing across Devices works without origin on the new host.
9. As a listener on a full SKU, I want `capabilities.origin_fetch` to reflect the Shell start / SKU flag even when origin download is not implemented yet, so that Cache chrome stays honest.
10. As a listener on a restricted SKU, I want `origin_fetch` false from the manifest-driven start path, so that store SKUs never report origin available by Rust default.
11. As a listener, I want playable local File paths from Device core, so that the Shell can decode audio without HTTP.
12. As a listener, I want Playlog and Player snapshots from Device core, so that I can see current / upcoming / past and drive playback.
13. As a listener, I want playhead report, Mark played, Skip, Stop, pause, and seek invoke paths on Rust, so that Shell transport and OS media commands stay coherent.
14. As a listener, I want Rate from Playlog to append the same Rating Events Python Peers merge, so that curation survives Sync.
15. As a listener, I want Tag add/remove from Playlog to append the same tag Events, so that Intent membership stays shared.
16. As a listener, I want Reject (confirm) and Un-reject from Playlog on Rust, so that never-again / restore rules match the product.
17. As a listener, I want Drop from an upcoming Playlog row on Rust, so that sequence trim + fillup semantics match ADR-0010 without a durable Drop Event.
18. As a listener, I want host→Dart section-id notices (ViewNoticeBus spine) on Rust, so that ShellViewHub soft-applies without polling.
19. As a listener, I want Peers and Cache sections to refresh from those notices after pair / Sync / fill, so that the pack loop feels live.
20. As a listener, I want Playlog and Player to refresh after annotate and play signals via notices, so that mid-listen curation stays trustworthy.
21. As a developer, I want unimplemented bridge methods to fail loudly with a documented capability / invoke matrix, so that Shell and agents do not assume silent no-ops.
22. As a developer, I want Flutter Device core call sites unchanged when the host is Rust, so that ShellViewHub and surfaces are not rewritten.
23. As a developer, I want the macOS host to select Rust via the existing backend seam, so that Python remains selectable for escape-hatch debugging.
24. As a developer, I want the packaged macOS daily-driver default flipped to Rust only after the two-bag green proof, so that listening is not broken mid-port.
25. As a developer, I want `TUNEBAG_CORE_BACKEND=python` (or equivalent) to remain after the flip as a desktop escape hatch, so that regressions are diagnosable.
26. As a developer, I want two desktop bags (Rust Shell ↔ Python Device) to prove the green slice, so that interop is mandatory, not optional.
27. As a developer, I want the same on-disk bag layout Python uses (identity, Event log, disposable Catalog snapshot, Cache paths), so that bags are interchangeable across hosts.
28. As a developer, I want Event types, signing, and per-author seq rules unchanged, so that Catalog projection merge stays one model.
29. As a developer, I want Peer listener routes for Event pull and File HEAD/GET parity with ADR-0011, so that Cache fill ports keep working.
30. As a listener, I want Metered and preferred-peer wait behavior preserved for peer fill planning where the green slice touches Cache, so that mobile data habits are not reinvented.
31. As a listener, I want Fill now / Fill all to remain invokable when peer supply exists even if origin is unimplemented, so that pack verbs do not hard-depend on yt-dlp.
32. As a listener, I want empty-bag / waiting-for-Peer chrome to remain understandable when no Peer has Synced yet, so that a fresh install does not look broken.
33. As a developer, I want start ABI to accept name, data directory, and origin_fetch (not only env), so that Android SKU meta-data can drive capability without process environment.
34. As a developer, I want section notice subscribe/unsubscribe on the C/FFI host surface (today missing on the AFK ABI), so that EventChannel wiring matches Python embed.
35. As a developer, I want golden / bridge parity tests extended from read-only snapshots to green-slice mutates and peer flows, so that regressions are caught at the Device core API seam.
36. As a developer, I want Android packaging to reuse this crate later without a second Rust API, so that dogfood 07 is host+NDK work, not a redesign.
37. As a developer, I want Catalog browse, Intent edit, Artist add/refresh/delete, Queue, and Explore seed out of this slice, so that scope stays the listen+pack loop.
38. As a developer, I want origin/`yt-dlp` implementation out of this slice, so that Peer fill is the packing proof.
39. As a developer, I want iOS xcframework and restricted-SKU APK smoke out of this slice, so that macOS prove → flip stays the gate.
40. As a developer, I want shell-dogfood 01 blocked on this green slice + flip, so that daily-driver stickiness is claimed on Rust, not Python embed.
41. As a developer, I want Chaquopy / full CPython-on-Android to stay wontfix, so that agents do not reopen the wheel wall.
42. As an agent author, I want this tracker as the implementation spec for ADR-0014’s green slice, so that work starts from acceptance stories rather than the AFK read-only README alone.
43. As a listener with a second desktop bag, I want pair → Sync → peer fill → play on Playlog/Player with Peers/Cache live, so that the green bar matches real dogfood before Android joins.
44. As a developer, I want Catalog maintenance effects that Rate/Reject/Drop/Played/Skip imply (Sequence fillup, Cache re-kick) to run on Rust for those verbs, so that annotate does not leave Sequences stale.
45. As a developer, I want Soft Reject / previous-File cushion timings to keep product meaning when those paths are touched, so that Playlog ◀ and Reject UX do not diverge by host language.

## Implementation Decisions

- **Host backend:** `tunebag-core` implements the Device core API (lifecycle, invoke JSON, section notices). Flutter call sites stay fixed; native plugins pick Rust vs Python on desktop.
- **Scope gate:** shell-dogfood ticket 08 tracks this slice; 01 dogfoods on Rust after flip; 07 is Android NDK/JNI host of the same crate; 02 waits on 01+07. Decision record: ADR-0014.
- **Port order:** (1) fresh bag + identity bootstrap; (2) pairing + trust Events; (3) Peer meet (mTLS) + Event Sync; (4) Cache fill from Peer; (5) playable/playlog + Shell play signals; (6) section notices; (7) Rate / Tag / Reject / Un-reject / Drop (+ maintenance side effects those verbs require). Origin download and Explore seed after.
- **Bootstrap:** create Device identity (Event-signing keypair + Device TLS cert material) and empty Event log in the Shell-supplied data directory. Do not require adb/sqlite copy for acceptance. Catalog starts empty; no Rust Explore/default Intent seed in this pass.
- **Interop:** same bag schema, Event payload/signing/seq, pairing transcript, and Peer meet protocol as Python DeviceAgent. Two-bag proof may be Rust Shell + Python Device; Rust-only mesh is not the acceptance path.
- **Start contract:** extend start so origin_fetch is an explicit argument from the Shell/SKU (Android manifest meta-data; desktop equivalent), not only `TUNEBAG_ORIGIN_FETCH`. Restricted must report false.
- **Notices:** expose subscribe/unsubscribe on the host ABI (parity with Python embed). Payloads remain section ids only; ShellViewHub refetches snapshots. No poll-based regress for green-slice acceptance.
- **Invoke matrix:** document which methods are implemented vs hard `NotImplemented` / unknown. Loud failure over silent empty success.
- **Surfaces in scope:** Playlog, Player, Peers, Cache. Catalog browse / Intents editing / Artist add may stay thin or broken.
- **Mutations in scope:** Rate, Tag, Reject, Un-reject, Drop, and play signals the Shell already uses (playhead, Mark played, Skip/Stop/pause/seek as needed for listen). Queue, Intent upsert, Artist verbs later.
- **Cache:** peer supply path required; origin fetch implementation later even when capability flag is true on full SKU.
- **macOS flip:** keep Python default until two-bag green proof; then packaged daily-driver default Rust; keep Python backend selectable as escape hatch.
- **Android:** out of implementation for this feature dir beyond “ABI and invoke table must not paint into a corner”; packaging is dogfood 07.
- **iOS / restricted APK smoke:** out of this spec.
- **Chaquopy:** remains wontfix; do not revive as product phone core.
- **Language/modules:** extend the existing Rust core session/invoke/catalog surface and whatever journal/pairing/peer/cache/playback ports are required for the green slice; prefer shared Event fixtures / parity with Python semantics over a parallel domain model.
- **ADR/glossary:** ADR-0013 packaging seam unchanged; ADR-0014 host timing; ADR-0011 Peer meet; product vocabulary from CONTEXT.md (Device, Peer, Catalog, Event log, Cache fill, Shell, Device core API, ShellViewHub).

## Testing Decisions

- **Good tests** assert external behavior at the Device core API / bridge (start, invoke outcomes, notice section ids, on-disk bag effects visible to a second Device)—not Rust private types, not Flutter widgets, not companion REST/SSE.
- **Primary seam:** Device core API / shell-host bridge (`bridge_start` / `bridge_invoke` / notices). Prior art: device shell-host bridge tests, Device core API tests, tunebag-core golden parity.
- **Interop seam:** Peer meet + Event Sync + peer File fill against a Python Device (or Python-seeded peer fixtures). Prior art: pairing tests, peer file HEAD/GET / cache share tests, multi-device Device core API tests.
- **Packaging contracts:** thin assertions that the host can load Rust, pass origin_fetch on start, and that Android remains fail-closed until linked—not a substitute for bridge behavior tests. Prior art: macOS/Android packaging contract tests.
- **Human gate:** two desktop bags pair → Sync → peer fill → listen + annotate on Playlog/Player with live Peers/Cache; then macOS default flip. pytest does not replace that smoke.
- **Not required:** Flutter golden/widget e2e as merge gate; re-deriving full Catalog projection matrices solely inside Rust unit tests when shared Event fixtures already cover merge rules.

## Out of Scope

- Origin/`yt-dlp` (or successor) download implementation.
- Explore / default Intent seed on first boot.
- Catalog browse completeness, Intent create/edit, Artist add/refresh/delete, Queue, and other companion-parity verbs beyond the green-slice list.
- Complete Rust Device port (everything Python DeviceAgent can do).
- Android APK NDK packaging and sideload smoke (dogfood 07).
- Restricted SKU APK smoke as a gate for this slice.
- iOS xcframework / App Store.
- Reviving Chaquopy or any full-Domain CPython-on-Android product path.
- Visual redesign, companion chrome parity, LATER.md packing features.
- Retiring `tunebag serve` / companion as a development tool.
- Changing Event log product rules, Peer meet security model, or Flutter Device core call-site shapes.

## Further Notes

- Tracker: `.scratch/rust-core-green-slice/` (this spec). Implementation tickets: `issues/01`–`09` (frontier: **01**).
- Dogfood pointer: `.scratch/shell-dogfood/issues/08-rust-core-green-slice.md` (and 01 / 07 / 02 dependency chain).
- Predecessor AFK: `.scratch/native-client/issues/12-tunebag-core-rust.md` — read-only lifecycle/snapshots; **not** product-ready.
- Chaquopy park: `.scratch/shell-dogfood/issues/06-android-embed-start-core.md` (`wontfix`).
- Product focus after flip: `.scratch/shell-dogfood/` ticket 01 on Rust.
- ADRs: 0013 (Shell + Device core API), 0014 (Rust host + green slice), 0011 (Peer meet), 0004 (pairing), 0008 (bag), 0010 (Drop).

## Answer

Green slice proven; packaged Shell defaults to Rust. See docs/adr/0014 and crates/tunebag-core. Python host sunset tracked in .scratch/python-sunset/.
