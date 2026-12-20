# Flutter Shell packaging and Device core API

Listeners need installable apps (macOS, Android, Linux, Windows, later iOS) that remain full Devices — identity, Event log, Catalog, Cache, Peer meet, Tunebag play signals — with one shared UI codebase. Today only `tunebag serve` plus the browser companion works; that path stays for development, but the product is an OS-packaged **Flutter Shell** per platform that hosts a headless **Device core** in-process. The Shell owns audio decode and the OS media session (Now Playing, lock screen, Bluetooth). Core owns Catalog, Event log, Cache fill, pairing, Peer meet, sequence policy, and playable local File paths. The Shell talks to core through a stable **Device core API** (FFI / platform channel). **Shell-over-HTTP**, **Shell-over-SSE**, and **companion-in-webview** are out of the product path.

Peer meet, mTLS Peer listener, Event pull, and Cache file share stay as [ADR-0011](0011-mtls-peer-meet-and-cache-file-share.md); the Shell does not speak to Peer listeners directly.

## Considered Options

- Long-term companion + WebView Shell — rejected; closing a browser must not define the product; store policy and headset controls need a native media stack.
- Product Shell reimplementing the UI listener / ViewSnapshotStore over HTTP/SSE — rejected; duplicates transport, cleartext alpha coupling, and blocks efficient in-process core.
- Separate apps per store with divergent features — rejected; **dual SKU** is one codebase gated by Device capability **`origin_fetch`** (full SKUs: yt-dlp-backed origin on; restricted store SKUs: off). Peer fill and Catalog sync still work when origin is off.
- SubprocessPlayer (ffplay/afplay) inside the packaged Shell — rejected for product playback; acceptable only for `tunebag serve` / companion-era agent playback.

## Decision

- Ship one Flutter **Shell** per OS; in-process **thin core host** may run today’s Python domain under the **Device core API** until `tunebag-core` (Rust) and a more efficient origin downloader replace it without changing Flutter call sites. Dogfood host timing and green-slice scope: [ADR-0014](0014-rust-device-core-shell-host.md).
- **Playback split:** Shell decodes and reports playhead / Played / Skip through the core API; core supplies paths, Assignment/sequence policy, Event append, peer yield-on-play, and Cache fill. OS media commands map in product terms: Play/Pause → core; Next → Skip; Previous → previous-File cushion / replay rules; Seek → Release timeline playhead.
- **Data directory** continuity: v1 uses `~/.tunebag/<device_name>/` (SQLite bag, TLS material, covers, music path index). Audio Files live under a configurable **`music_dir`** (default `…/<device_name>/music`) with a readable `artist/year - title/…` tree on the Rust host; legacy opaque `blobs/` migrates on start. One primary Device identity per install by default.
- **UI listener** (cleartext HTTP/SSE, ViewSnapshotStore) is **companion + `tunebag serve` only** for development; the companion is retired as the default product UI (listeners use the packaged Shell).

## Consequences

- Agents and implementers treat `docs/UI-ACTIONS.md` as the companion interaction contract; Flutter ports reuse verb *semantics*, not REST/SSE subscribe plumbing.
- Tests and acceptance for the Shell should assert at the **Device core API** and **capability** seams (including `origin_fetch` and Shell lifecycle), not Flutter widget trees or companion HTTP routes.
- Restricted SKU with an empty bag and no reachable full Peer is expected UX; do not “fix” by silently re-enabling origin.
- Optional later Devices (standalone web player, CLI) are independent installs, not a forever webview around the old companion inside the Shell.