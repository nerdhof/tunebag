# 08: Rust Device core green slice (macOS prove → flip)

**What to build:** Extend `tunebag-core` past the native-client 12 AFK read-only slice so a packaged Shell can **fresh-install → pair → Sync → peer fill → Playlog listen** with **section notices** and **Rate / Tag / Reject / Un-reject / Drop** (+ Shell play signals). Prove on **two desktop bags** (Rust Shell ↔ Python Device is required interop). Then flip macOS daily-driver default to Rust. Unblocks ticket 01 stickiness-on-Rust and ticket 07 Android host of the same crate.

**Blocked by:** —

**Status:** resolved

**Spec:** [`.scratch/rust-core-green-slice/spec.md`](../../rust-core-green-slice/spec.md)

- [x] Fresh bag + Device identity bootstrap (empty Catalog; no Explore seed in Rust yet)
- [x] Pairing session + trust Events (same protocol as Python)
- [x] Peer meet (mTLS) + Event Sync (same wire as Python; [ADR-0011](../../../docs/adr/0011-mtls-peer-meet-and-cache-file-share.md))
- [x] Cache fill from Peer (origin download later; start ABI threads SKU `origin_fetch`)
- [x] Playable path / playlog + Shell play signals (playhead, Mark played, Skip/Stop as needed)
- [x] Section notices → EventChannel (no poll regress for ShellViewHub)
- [x] Mutations: Rate / Tag / Reject / Un-reject / Drop Event append
- [x] Two-bag desktop proof green; then macOS packaged default → Rust (`TUNEBAG_CORE_BACKEND=python` escape hatch remains)
- [x] Invoke / capability matrix documented for methods still `NotImplemented`
- [x] Human GUI pass on packaged macOS Shell (manual dogfood; good enough for now)

## Answer

- Scripted proof (rust-core-green-slice ticket 09): `tests/test_tunebag_core_two_bag_proof.py` (fresh Rust bag ↔ live Python Device: pair → Sync → peer fill → listen → annotate, notices, restart) plus the per-step interop tests listed in the spec.
- macOS packaged default is Rust; `TUNEBAG_CORE_BACKEND=python` is the escape hatch (`crates/tunebag-core/README.md`, macOS backend selection).
- **Human GUI gate (2026-12-13):** manual testing accepted; ticket closed. Catalog / Intents / Activity tabs and Metered remain `NotImplemented` on Rust (thin surfaces by design). Stickiness moves to ticket 01.

## Acceptance

Two desktop bags complete pair → Sync → peer fill → listen on Playlog/Player with Peers/Cache live via notices, and Rate/Tag/Reject/Drop trustworthy on the Rust-backed Shell. Surfaces beyond Playlog/Player/Peers/Cache may stay thin. Restricted SKU and iOS out of this ticket.

## Working notes

- Decision: [ADR-0014](../../../docs/adr/0014-rust-device-core-shell-host.md).
- Full stories / seams / out-of-scope: the linked spec (Status: `ready-for-agent`).
- Port order matches checklist above; Catalog browse / Intents edit / Artist add / origin/`yt-dlp` later.
- Same on-disk bag + Event signing as Python — interop is the proof, not a Rust-only mesh.
- Android packaging is ticket 07 (same green slice on NDK/JNI), not a second design.
- Predecessor AFK: `.scratch/native-client/issues/12-tunebag-core-rust.md` (read-only; not product-ready).
