# 02: Multi-device pack loop smoke

**What to build:** Once single-device listen is sticky (ticket 01), smoke the pack-across-devices loop: Android full SKU against a real bag, pairing / Sync reliability, and empty-bag / “waiting for Peer” clarity when origin is gated. Prefer Peer fill path reliability over new Catalog features.

**Blocked by:** 11 (07 + 01 + 08 done; locator rediscovery before multi-device smoke)

**Status:** ready-for-human

- [ ] Android full SKU install smoke against a real bag (install → pair → fill → play) — Rust Device core host (tickets 08 + 07), not Chaquopy (06 wontfix)
- [ ] Pairing + Sync hardened for the friction found in that smoke
- [ ] Empty-bag / “waiting for Peer” chrome understandable when origin is off or Peer missing
- [ ] Peer-preferred fill path preferred over new Catalog / LATER features for fixes in this gate
- [ ] iOS left parked (native-client 14 stub)—not in this ticket

## Working notes

Tunebag’s differentiator is packing across Devices. This gate starts after ticket 01 listen is sticky; if phone pairing/fill is already the main pain during 01, pull that friction forward without waiting on polish.

**Done when**

A laptop Shell + phone full SKU can pair, sync Catalog, fill via Peer when possible, and play from Playlog on a real bag—with remaining gaps filed surgically.
