# 12: tunebag-core (Rust) behind same Device core API

**What to build:** Replace the Python-under-host backend with `tunebag-core` (Rust) implementing the same Device core API so Flutter call sites do not change. Companion/`serve` may still use Python until explicitly migrated or retired.

**Blocked by:** 07 (Android full SKU)

**Status:** ready-for-agent

- [ ] Shell on at least one desktop and Android talks only to the Device core API backed by Rust
- [ ] Catalog, pairing, Cache fill, and play signal paths keep product semantics
- [ ] Flutter Shell requires no call-site rewrite for the backend swap
- [ ] Python host is no longer required for the packaged Shell path
