# 14: Cache fill kick on download opportunity

**What to build:** Kick `request_fill` whenever Peer supply may become actionable — Shell open, unmetered Wi‑Fi / peer-online FGS up, and trusted mDNS rediscovery — so pending Explore Assignments do not sit idle until manual Sync or play.

**Blocked by:** 13 (peer-online FGS)

**Status:** ready-for-human

## Acceptance

- [ ] Open Shell on unmetered Wi‑Fi with paired laptop holding Explore supply → fill starts without tapping Sync / Fill (notif may show `fill`; Cache pending shrinks).
- [ ] Lose Wi‑Fi then regain (or Exit then resume) → fill kicked again when online returns.
- [ ] Laptop Locator changes / mDNS rediscovery on phone → fill kicked after meet (even if Catalog pull applied 0 Events).

## Working notes

- FGS does not run fill; it only keeps the Peer listener alive. Kicks live in Rust `follow_discovered`, Dart startup + `TunebagOnlineCoordinator` online transition, and Python `_meet_discovered_peer`.
- Root cause of “many pending Explore mixes”: no startup fill (stale “Dart kicks after first frame” comment) and no fill on rediscovery when Assignments already exist.

## Implementation (agent)

- Rust: `PeerSync::heal_and_request_fill` from nudge + `follow_discovered`.
- Dart: post-frame `requestFill` after `attachHub`; coordinator kicks on `_wantOnline` false→true.
- Python: `_meet_discovered_peer` calls `request_fill` after rediscovery sync.
- Tests: `discovery.rs` idle wait; `test_lan_rediscovery_mdns` mock; `tunebag_online_coordinator_test` online kick.
