# tunebag-core (Rust)

Headless Device core behind the same C ABI as macOS `PythonEmbed.h` (`tunebag_core_*`).

## AFK slice (ticket 12)

- `cdylib` + C ABI (`include/tunebag_core.h`)
- Session lifecycle: `bridge_start` / `stop` / `ping` on an existing `~/.tunebag/<name>/tunebag.sqlite` bag (bootstrap still Python `DeviceAgent` today)
- Read-only `bridge_invoke` parity for Flutter-stable methods: `capabilities`, `isMetered`, `intents`, `peersSnapshot`, `cacheSnapshot`, `cacheSupplyHeadline`, `playerState` (catalog snapshot JSON from SQLite)
- Golden tests: `tests/test_tunebag_core_golden.py` + `crates/tunebag-core/tests/golden_parity.rs`
- macOS: `TUNEBAG_CORE_BACKEND=rust` + `TUNEBAG_CORE_LIB` (see `scripts/build_tunebag_core.sh`)

## Not ported yet

| Area | Python anchor |
|------|----------------|
| First-boot bag + Explore seed | `agent.seed_default_intents_if_empty` |
| Event append / projection writes | `catalog_journal`, `projection` |
| Playback transport + playhead | `playback`, `agent.begin_shell_transport` |
| Cache fill + origin | `cache_fill`, `origin_download` (native HTTP + `ytdlp_backend` fallback) |
| Pairing / SAS | `pairing` |
| Peer mTLS HTTPS + mDNS | `web.create_peer_app`, `discovery` |
| Catalog/intent mutation bridge methods (ticket 09+) | `device_shell_host.bridge_invoke` |

## Build

```bash
./scripts/build_tunebag_core.sh          # debug dylib path on stdout
RELEASE=1 ./scripts/build_tunebag_core.sh
```

## iOS (ticket 14 — blocked)

`build_tunebag_core.sh` emits macOS `.dylib` and Linux `.so` only. iOS Shell needs `TunebagCore.xcframework` (static + FFI) — see `scripts/bundle_tunebag_core_ios.sh`. Until then, `TunebagDeviceCore` iOS uses `StubHostBridge.swift` and `start` returns `START_FAILED`.