# 05: Peer meet (mTLS) + Sync

**What to build:** After pairing, Rust meets the Python Peer over mTLS (ADR-0011) and Sync exchanges Events so Catalog converges (empty Rust bag gains Intents/Releases from the Peer).

**Blocked by:** 04

**Status:** ready-for-agent

- [ ] Peer meet uses mTLS + cert pin compatible with Python Peer listener
- [ ] Event pull / Sync updates local Event log and Catalog
- [ ] Discovery or Locator path sufficient for the two-bag proof (mDNS as needed for meet)
- [ ] After Sync, relevant snapshots are non-empty from peer-authored Catalog data
- [ ] Interop tests: Rust core ↔ Python Device Sync at the bridge / Peer seam
