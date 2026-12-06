# 08: Restricted SKU flavor (`origin_fetch` off)

**What to build:** A store-safe build flavor of the same codebase with `origin_fetch` off. Peer fill and Catalog sync remain; UI explains empty bag when no Peer can supply. Not a second app with divergent features.

**Blocked by:** 07 (Android full SKU)

**Status:** ready-for-agent

- [ ] Restricted flavor does not attempt origin download
- [ ] Peer Cache fill and Catalog sync still succeed when a Peer can supply
- [ ] Listener sees clear waiting-for-peer / origin-unavailable messaging when Cache cannot fill
- [ ] Full and restricted share one codebase gated by capability, not forked product logic
