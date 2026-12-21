# Rust `tunebag-core` as packaged Shell Device core host

Chaquopy / full-Domain CPython-on-Android failed on native wheels (`pydantic-core` and earlier cliffs). The packaged Shell needs an in-process Device core behind the existing Device core API ([ADR-0013](0013-flutter-shell-packaging.md)). We host **`tunebag-core` (Rust)** for **Android**, **macOS**, **Linux**, and **Windows**. Phone and laptop share one crate; Android is NDK/JNI over the same C ABI, not a second product. The desktop Python Device embed and `TUNEBAG_CORE_BACKEND=python` escape hatch are **removed** (see `.scratch/python-sunset/`).

## Considered Options

- Keep chasing Python-on-Android (Chaquopy / custom wheels) — rejected; packaging is a portability project, not dogfood.
- Android-only Rust wedge; macOS stays Python for daily driver — rejected; we want one backend under dogfood and earlier interop proof.
- Full Device port before any Shell flip (every Catalog/origin/companion verb) — rejected as the reliability track; green slice is bootstrap → pair → Peer meet/Sync → peer fill → play + notices + Rate/Tag/Reject/Drop/play signals; origin download and thin Catalog/Intents/Artist verbs stay later ([ADR-0013](0013-flutter-shell-packaging.md) long-term still holds).
- Keep Python as a forever desktop escape hatch — rejected once Rust green slice + origin fetch + mesh listening were sticky on Shell.

## Consequences

- Rust owns bag layout, Event types/signing, and mTLS Peer meet ([ADR-0011](0011-mtls-peer-meet-and-cache-file-share.md)). Historical Python-signed Event fixtures remain for interop regression only.
- Fresh install seeds Explore on an empty Event log (lone-bag bootstrap); Sync still brings Releases / peer Catalog. No seeded-sqlite copy as the acceptance path.
- `origin_fetch` comes from Shell start/SKU (extend C start ABI).
- Implementation history: `.scratch/rust-core-green-slice/spec.md`. Dogfood tickets 01 / 07 / 08; sunset: `.scratch/python-sunset/`.

**Status:** Packaged Shells on macOS, Linux, Windows, and Android default to **Rust only**. Mesh Shell verbs `focusIntent`, `playIntent`, and `previousRestore` ([ADR-0017](0017-mesh-listening-focus-and-current.md)) are Rust Device core + Shell. Origin fetch / yt-dlp parity: [`.scratch/rust-origin-fetch/`](../../.scratch/rust-origin-fetch/spec.md) (resolved).
