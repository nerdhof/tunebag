# 01: Fill policy — preferred-origin, Metered, Fill now/all, setMetered

**What to build:** Port Python CacheFill actionable gating into Rust so origin is only attempted when policy allows; implement `setMetered` / `isMetered`.

**Blocked by:** None

**Status:** resolved

- [x] `requestFill` stores `overrideIntentId` / `overrideAllIntents` for the next pass
- [x] Preferred-origin wait among assigned live devices (lowest priority, device_id)
- [x] `_origin_fetch_allowed` parity (SKU flag, metered allowlist, overrides)
- [x] `setMetered` / `isMetered` with `supported: true`
- [x] After fill, preferred-origin Device nudges peers waiting on us
- [x] In-crate policy unit tests vs Python oracle behavior

## Answer

Policy helpers and `request_fill_with` live in `cache_fill.rs`; `setMetered` / `isMetered` are live invokes. `cache_fill::policy_tests` covers origin-off, preferred wait, Fill override, and metered allowlist.
