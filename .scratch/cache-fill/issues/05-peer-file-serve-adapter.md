# 05: Peer File serve adapter

**What to build:** Trusted Peers still HEAD/GET File (and the File-share serve routes that belong with that) over mTLS Peer meet, but those serve paths live in a Peer File serve adapter outside the Cache fill pass module. Cache fill keeps `POST /api/fill` and the fill pass. Pinning, pull-style share, and route ordering stay as ADR-0011.

**Blocked by:** 04 — Fill plan module

**Status:** ready-for-agent

- [ ] File (and related File-share) serve routes live outside Cache fill pass ownership
- [ ] `POST /api/fill` remains on Cache fill
- [ ] Pairing / peer listener still dispatches; mTLS pin gate unchanged
- [ ] Existing peer File share / meet tests stay green without behavior change

## Comments

- Architecture deepen candidate 2b. Client pull already has its own module; this is the serve side.
