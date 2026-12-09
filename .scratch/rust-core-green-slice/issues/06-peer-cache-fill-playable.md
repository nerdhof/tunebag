# 06: Peer Cache fill + playable path

**What to build:** Rust Cache fill pulls File bytes from a live Peer (no origin download required) and exposes playable local paths so the Shell can decode assigned Releases.

**Blocked by:** 05

**Status:** ready-for-agent

- [ ] `requestFill` (and related Cache invokes) prefer Peer supply; origin remains unimplemented
- [ ] Complete Release Files land in local Cache; Cache snapshots / supply headline reflect progress
- [ ] `playablePath` (or equivalent) returns local paths for a peer-filled Release
- [ ] Full-SKU `origin_fetch` true does not imply origin download works yet
- [ ] Interop tests: peer File HEAD/GET fill into Rust bag at the Device core / Peer seam
