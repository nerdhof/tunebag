# 05: macOS Peers + Cache status

**What to build:** Peers (PIN/QR pair, SAS confirm, sync) and Cache status (including waiting-for-peer / origin-capable messaging) inside the macOS Shell, calling Device core—not the companion.

**Blocked by:** 03 (macOS Flutter Shell host)

**Status:** ready-for-agent

- [ ] Listener can show pairing offer, join, and confirm SAS from the Shell
- [ ] Catalog sync with a trusted Peer works from the Shell after pair
- [ ] Cache status surfaces local vs waiting-for-peer vs origin-capable fill honestly
- [ ] Shell never talks to Peer listeners directly (core owns Peer meet)
