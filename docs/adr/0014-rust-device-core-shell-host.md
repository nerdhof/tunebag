# Rust `tunebag-core` as packaged Shell Device core host

Chaquopy / full-Domain CPython-on-Android failed on native wheels (`pydantic-core` and earlier cliffs). The packaged Shell still needs an in-process Device core behind the existing Device core API ([ADR-0013](0013-flutter-shell-packaging.md)). We host **`tunebag-core` (Rust)** for **Android**, **macOS**, **Linux**, and **Windows**: dogfood stickiness (shell-dogfood 01) runs on Rust once a green slice is proven, not on indefinite Python embed. Python remains a desktop `TUNEBAG_CORE_BACKEND=python` escape hatch only. Phone and laptop share one crate; Android is NDK/JNI over the same C ABI, not a second product.

## Considered Options

- Keep chasing Python-on-Android (Chaquopy / custom wheels) — rejected; packaging is a portability project, not dogfood.
- Android-only Rust wedge; macOS stays Python for daily driver — rejected; we want one backend under dogfood and earlier interop proof.
- Full Device port before any Shell flip (every Catalog/origin/companion verb) — rejected as the reliability track; green slice is bootstrap → pair → Peer meet/Sync → peer fill → play + notices + Rate/Tag/Reject/Drop/play signals; origin download and thin Catalog/Intents/Artist verbs stay later ([ADR-0013](0013-flutter-shell-packaging.md) long-term still holds).

## Consequences

- Rust must keep **Python Peer interop**: same bag layout, Event types/signing, and mTLS Peer meet ([ADR-0011](0011-mtls-peer-meet-and-cache-file-share.md)).
- Fresh install seeds Explore on an empty Event log (lone-bag bootstrap); Sync still brings Releases / peer Catalog. No seeded-sqlite copy as the acceptance path.
- `origin_fetch` comes from Shell start/SKU (extend C start ABI); origin fetch implementation may lag the flag.
- Implementation spec: `.scratch/rust-core-green-slice/spec.md`. Dogfood tickets 01 / 07 / 08; native-client 12 AFK read-only slice is not product-ready.

**Status (ticket 09):** the green slice is proven on two desktop bags (`tests/test_tunebag_core_two_bag_proof.py`) and the packaged macOS Shell defaults to Rust; `TUNEBAG_CORE_BACKEND=python` is the escape hatch. **Linux and Windows packaged Shells also default to Rust** (same C ABI + plugin bridges; Avahi / Win32 DNS-SD for LAN discovery; GitHub Release publishes x64 tar.gz / zip). The Python Device-core host does **not** implement the mesh Shell verbs `focusIntent`, `playIntent`, or `previousRestore` ([ADR-0017](0017-mesh-listening-focus-and-current.md)): it only projects the mesh Events (Event + projection floor), so Focus intent / Play intent / Previous-restore need the Rust host.

**Status (rust-origin-fetch):** Cache fill origin parity (peer-first, Metered / preferred-origin / Fill now, native HTTP + yt-dlp CLI) is tracked in [`.scratch/rust-origin-fetch/`](../../.scratch/rust-origin-fetch/spec.md). The green-slice decision that “origin may lag the flag” no longer describes current product focus.
