# 04: Pairing session ↔ Python Peer

**What to build:** A Rust-backed Shell completes ephemeral pairing (offer / join / SAS confirm) with a Python Device and records the same trust Events, so Peers show as paired.

**Blocked by:** 03

**Status:** ready-for-agent

- [ ] `pairSession*` invokes drive PIN/QR offer, join, confirm, cancel/refresh as needed for Shell Peers
- [ ] Trust Events append and project so both sides agree on pairing
- [ ] Interop proof: Rust Shell ↔ Python Device pairing succeeds
- [ ] Bridge tests cover pairing round-trip at the Device core API seam (Python Peer fixture or live agent)
