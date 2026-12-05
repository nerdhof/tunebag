# 03: Replace-don’t-layer fill policy tests

**What to build:** Fill policy is locked at the Cache fill interface with fake `CacheFillPorts` (catalog, peers, Metered, origin factory, Release Cache, prune/folders, view marks). DeviceAgent keeps only wiring/smoke that delegates reach Cache fill. Redundant agent-level policy assertions are removed. HTTPS PeerHandle fill parity still asserts through the fill interface (not DeviceAgent private helpers).

**Blocked by:** 01 — Extract Cache fill sync pass; 02 — Move request_fill coalesce onto Cache fill

**Status:** ready-for-agent

- [ ] Core fill policy suites (ordering, peer vs origin, Metered + Fill now/Fill all, preferred-origin, failures, coalesce) target Cache fill + fake ports
- [ ] HTTPS PeerHandle fill parity targets the fill interface
- [ ] DeviceAgent retains only thin wiring/smoke for delegates / HTTP where needed
- [ ] Redundant agent-private policy tests are deleted once the module suites are green
- [ ] Release Cache `ensure_complete` tests remain on Release Cache (not re-asserted as fill-policy)

## Comments
