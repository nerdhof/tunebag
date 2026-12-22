# 11: LAN discovery via platform NSD (Rust hosts)

**What to build:** Port Python mDNS behavior to **macOS Shell (Rust)** and **Android full SKU (Rust)** using **platform DNS-SD** (not a Rust multicast crate): advertise the Peer HTTPS Locator, browse `_tunebag._tcp.local.`, refresh **paired** Peer locator hints, and surface **unknown** ads as Peers UI `candidates`. Wire format must match [`discovery.py`](../../../src/tunebag/discovery.py) / `tunebag serve` zeroconf.

**Blocked by:** 08 (green slice), 07 (Android Rust host)

**Status:** ready-for-human
**Agent:** claimed 2026-12-13

## Decisions (2026-12-13)

1. **Seam:** **Platform NSD** — macOS `NetService` + `NetServiceBrowser` in the Device core plugin; Android `NsdManager` register/discover. Rust `tunebag-core` owns trust processing (fetch pairing payload, match paired keys, update `locator_hints`, fill `candidates`); native owns multicast I/O and permissions.
2. **v1 slice:** advertise when Peer listener URL is known; browse on **`refreshDiscovery`** (Peers UI / explicit) and once after session **start**; trusted-key path refreshes hints + best-effort meet/sync; unknown → `candidates` only. **Also in tree (2026-12-21):** offline `tick_discovery` with **60s→15m exponential backoff** (skip/reset while any trusted Peer is live; reset on Wi‑Fi/path change) + Wi‑Fi/path-change debounced browse; Android capability callbacks fingerprint-gated (macOS path fingerprint parity); advertise host refresh + NSD resolve preference after WLAN change. **Still defer:** background browse while killed, Python embed mDNS default-on, iOS Bonjour.

## Acceptance

- [x] **Interop wire:** Service type `_tunebag._tcp.local.`; TXT/props include `name`, `fingerprint` (or `short_code`), `locator` (HTTPS Peer URL), `pairing` (`0`/`1`). Rust Shell ad is visible to Python `tunebag serve` browse and vice versa.
- [x] **Advertise:** When this Device’s Peer listener is up, native registers NSD with the same Locator as `GET /api/pairing` / pairing offer URL; withdraw on session shutdown.
- [x] **Browse + core processing:** `refreshDiscovery` runs a native browse pass, delivers ads to core; core fetches `GET {locator}/api/pairing` before trusting (Python `_process_browse` parity). Self-locator filtered.
- [x] **Trusted paired Peer:** matching `public_key_pem` / fingerprint → persist locator hint, meet (mTLS pin), optional Catalog sync — without re-pair or typed URL.
- [x] **Unknown Peer:** appears in `peersSnapshot.candidates` only; trust still requires PIN/SAS pair (no silent trust).
- [x] **Paste / Save locator:** unchanged escape hatch when mDNS unavailable.
- [ ] **macOS Rust host smoke:** two Devices on LAN (e.g. Rust Shell + Python `tunebag serve`, then Rust + Rust) rediscover after port/IP change without manual locator edit.
- [ ] **Android smoke:** phone finds laptop Peer on LAN via Peers refresh; pair or sync without pre-typed laptop URL when AP allows multicast (AP isolation still out of scope).
- [x] **Tests:** injectable fake discovery at the core seam (no live multicast in default unit tests); contract test documents TXT field parity with Python.

## Out of scope (this ticket)

- Cross-network relay; mDNS on Python Flutter embed by default; background browse while killed; iOS; restricted APK store SKU gates.

## Working notes

- Python reference: [`MdnsLanDiscovery`](../../../src/tunebag/discovery.py), [`DeviceAgent._process_browse`](../../../src/tunebag/agent.py), durable-sync [07](../durable-sync/issues/07-lan-rediscovery-mdns.md) (resolved on Python).
- Flutter Peers UI already renders `candidates`; no chrome epic.
- Unblocks [02](02-multi-device-pack-loop.md) (locator friction from [10](10-android-laptop-peer-sync-smoke.md)).

## Implementation sketch

| Layer | Responsibility |
|-------|----------------|
| **macOS plugin** (`TunebagDeviceCore`) | `NetService` register/update when core exposes Peer Locator + pairing flag; browser on `refreshDiscovery`; pass decoded ads to core (JSON). |
| **Android plugin** | `NsdManager` service type `_tunebag._tcp.local.`; multicast permission; same bridge. |
| **`tunebag-core`** | `reportDiscoveryBrowse(ads)` (or `refreshDiscovery` with payload): pairing fetch, trusted vs candidate split, `remember_locator`, peer meet/sync hooks; `peers_snapshot()` returns live `candidates`. |
| **Start hook** | After `start` + listener bind, plugin begins advertise; optional automatic first browse. |

`TUNEBAG_SHELL_ENABLE_BACKGROUND` Python path unchanged.

## Comments

- 2026-12-13: Core + native NSD + Peers **Refresh LAN** landed. Remaining: human LAN smoke (macOS Rust↔Python / Rust↔Rust; Android phone↔laptop). Paste locator still works.
- 2026-12-21: WLAN rediscovery — refresh advertise host on `discoveryAdvertisement`; NSD prefer resolved host when TXT stale; `refreshDiscovery(ads)` re-probes meet; native Wi‑Fi/`NWPathMonitor` debounced browse + offline tick with 60s→15m backoff (skip/reset while a trusted Peer is online; Android capability fingerprint). Human smoke still open (port/IP change without manual locator).
- 2026-12-21: Battery cheap wins — FGS coordinator poll 30s peers-only (fill via hub notices); Android Wi‑Fi fingerprint; discovery tick backoff.