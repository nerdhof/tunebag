# 05: Peer File serve adapter

**What to build:** Trusted Peers still HEAD/GET File (and the File-share serve routes that belong with that) over mTLS Peer meet, but those serve paths live in a Peer File serve adapter outside the Cache fill pass module. Cache fill keeps `POST /api/fill` and the fill pass. Pinning, pull-style share, and route ordering stay as ADR-0011.

**Blocked by:** 04 — Fill plan module

**Status:** resolved

- [x] File (and related File-share) serve routes live outside Cache fill pass ownership
- [x] `POST /api/fill` remains on Cache fill
- [x] Pairing / peer listener still dispatches; mTLS pin gate unchanged
- [x] Existing peer File share / meet tests stay green without behavior change

## Comments

- Architecture deepen candidate 2b. Client pull already has its own module; this is the serve side.
- Resolved in `3bc47b9` (route tests over mTLS, written against the old code) and `74e0a57` (move to `crates/tunebag-core/src/peer_file_serve.rs`). Merged with 06 in `a99e6c6`; `cargo test -p tunebag-core`: 438 passed.
- Seen while testing, not changed: `playlog_listen::skip_is_an_immediate_sticky_skipped_and_advances_from_the_focused_intent` is flaky, also on the integrate tip before this ticket (5 of 150 suite runs at `33c545e`).
