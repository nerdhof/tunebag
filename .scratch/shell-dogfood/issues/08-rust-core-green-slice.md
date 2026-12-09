# 08: Rust Device core green slice (macOS prove → flip)

**What to build:** Extend `tunebag-core` past the native-client 12 AFK read-only slice so a packaged Shell can **fresh-install → pair → Sync → peer fill → Playlog listen** with **section notices** and **Rate / Tag / Reject / Un-reject / Drop** (+ Shell play signals). Prove on **two desktop bags** (Rust Shell ↔ Python Device is required interop). Then flip macOS daily-driver default to Rust. Unblocks ticket 01 stickiness-on-Rust and ticket 07 Android host of the same crate.

**Blocked by:** —

**Status:** ready-for-agent

**Spec:** [`.scratch/rust-core-green-slice/spec.md`](../../rust-core-green-slice/spec.md)

- [ ] Fresh bag + Device identity bootstrap (empty Catalog; no Explore seed in Rust yet)
- [ ] Pairing session + trust Events (same protocol as Python)
- [ ] Peer meet (mTLS) + Event Sync (same wire as Python; [ADR-0011](../../../docs/adr/0011-mtls-peer-meet-and-cache-file-share.md))
- [ ] Cache fill from Peer (origin download later; start ABI threads SKU `origin_fetch`)
- [ ] Playable path / playlog + Shell play signals (playhead, Mark played, Skip/Stop as needed)
- [ ] Section notices → EventChannel (no poll regress for ShellViewHub)
- [ ] Mutations: Rate / Tag / Reject / Un-reject / Drop Event append
- [ ] Two-bag desktop proof green; then macOS packaged default → Rust (`TUNEBAG_CORE_BACKEND=python` escape hatch remains)
- [ ] Invoke / capability matrix documented for methods still `NotImplemented`

## Acceptance

Two desktop bags complete pair → Sync → peer fill → listen on Playlog/Player with Peers/Cache live via notices, and Rate/Tag/Reject/Drop trustworthy on the Rust-backed Shell. Surfaces beyond Playlog/Player/Peers/Cache may stay thin. Restricted SKU and iOS out of this ticket.

## Working notes

- Decision: [ADR-0014](../../../docs/adr/0014-rust-device-core-shell-host.md).
- Full stories / seams / out-of-scope: the linked spec (Status: `ready-for-agent`).
- Port order matches checklist above; Catalog browse / Intents edit / Artist add / origin/`yt-dlp` later.
- Same on-disk bag + Event signing as Python — interop is the proof, not a Rust-only mesh.
- Android packaging is ticket 07 (same green slice on NDK/JNI), not a second design.
- Predecessor AFK: `.scratch/native-client/issues/12-tunebag-core-rust.md` (read-only; not product-ready).
