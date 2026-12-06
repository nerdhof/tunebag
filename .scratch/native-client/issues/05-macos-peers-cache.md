# 05: macOS Peers + Cache status

**What to build:** Peers (PIN/QR pair, SAS confirm, sync) and Cache status (including waiting-for-peer / origin-capable messaging) inside the macOS Shell, calling Device core—not the companion.

**Blocked by:** 03 (macOS Flutter Shell host)

**Status:** resolved

- [x] Listener can show pairing offer, join, and confirm SAS from the Shell
- [x] Catalog sync with a trusted Peer works from the Shell after pair
- [x] Cache status surfaces local vs waiting-for-peer vs origin-capable fill honestly
- [x] Shell never talks to Peer listeners directly (core owns Peer meet)

## Answer

Peers and Cache tabs in Flutter shell call `DeviceCoreApi` peers/cache snapshots and pairing verbs via unified `bridge_invoke`. `cache_supply_headline` mirrors companion messaging; sync/fill via core only. Tests: `tests/test_device_core_peers_cache.py`, `tests/test_device_shell_host.py` (peers/cache bridge), `apps/shell/test/peers_cache_smoke_test.dart`.

- Ticket: `ticket/native-client-05-macos-peers-cache` @ `9ab4d60`
- Integrated on: `integrate/native-client` @ `cc65672` (merge commit)