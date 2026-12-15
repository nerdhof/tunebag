# 01: Mesh listening Events + Catalog projection

**What to build:** Catalog can store and merge mesh **Focused Intent**, **Current Release**, and **Listening mode** from new Event-log entries on Rust and Python, with projection version bump and interop tests—so peers that sync Events agree on Focus/Current/mode before any transport UX changes.

**Blocked by:** None (can start immediately).

**Status:** ready-for-agent

- [ ] New Event types (or equivalent payloads) for Focused Intent, Current Release, and Listening mode on Rust + Python
- [ ] Catalog projection LWW (mesh-wide single values) for those fields; replay/boot safe
- [ ] `PROJECTION_VERSION` bumped in lockstep; event interop tests green
- [ ] Section notices invalidate playlog/player (or equivalent) when these Events apply

## Acceptance

Append Focus / Current / mode Events on one bag, export/import or pull into another → both Catalogs show the same Focused Intent, Current Release, and Listening mode. No Shell behaviour change required in this ticket.
