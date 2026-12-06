# 14: iOS Shell (likely restricted SKU first)

**What to build:** An iOS Flutter Shell on the same Device core API stack, with Control Center / lock screen / Bluetooth remote commands, likely shipping first as a restricted (`origin_fetch` off) SKU for App Store policy.

**Blocked by:** 12 (tunebag-core Rust), 08 (Restricted SKU flavor)

**Status:** ready-for-agent

- [ ] iOS install is a full Device (identity, Catalog, Cache, Peer meet) via core
- [ ] Remote commands / Now Playing drive Play/Pause/Skip/Previous with Tunebag semantics
- [ ] First store-oriented build can run with `origin_fetch` off and Peer fill
- [ ] No Shell HTTP/SSE; same Flutter↔core API as other platforms
