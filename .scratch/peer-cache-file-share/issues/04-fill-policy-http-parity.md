# 04: Fill policy parity for HTTPS Peers

**What to build:** Shared peer-handle for in-proc and HTTPS Peers. Preferred-origin wait, peer supply, and nudge waiting peers work across two serve processes over Peer meet.

**Blocked by:** 02: mTLS Event pull hard cut; 03: File HEAD/GET + HTTP PeerBytes

**Status:** ready-for-human

- [x] Preferred-origin / supply / nudge no longer in-proc-only
- [x] Fill nudge via authenticated request on Peer listener
- [x] Integration test: two agents over mTLS — shared Release origin once, peer copy to the other
- [x] In-proc `connect()` path still green without HTTPS

## Comments

- Spec: `.scratch/peer-cache-file-share/spec.md`. ADR-0011. Primary acceptance seam.
- Implemented: `PeerHandle` (`InProcPeerHandle` / `HttpPeerHandle`); fill policy uses live handles for preferred-origin, supply, and nudge; Peer listener `POST /api/fill` under mTLS; `HttpPeerBytes.has_release` for HEAD probes on the fill path. Acceptance: `tests/test_fill_policy_http_parity.py`. In-proc regression: existing `tests/test_fill_caches.py` still green.
