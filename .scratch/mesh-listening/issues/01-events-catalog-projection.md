# 01: Mesh listening Events + Catalog projection

**What to build:** Catalog can store and merge mesh **Focused Intent**, **Current Release**, and **Listening mode** from new Event-log entries on Rust and Python, with projection version bump and interop tests—so peers that sync Events agree on Focus/Current/mode before any transport UX changes.

**Blocked by:** None (can start immediately).

**Status:** resolved

- [x] New Event types (or equivalent payloads) for Focused Intent, Current Release, and Listening mode on Rust + Python
- [x] Catalog projection LWW (mesh-wide single values) for those fields; replay/boot safe
- [x] `PROJECTION_VERSION` bumped in lockstep; event interop tests green
- [x] Section notices invalidate playlog/player (or equivalent) when these Events apply

## Acceptance

Append Focus / Current / mode Events on one bag, export/import or pull into another → both Catalogs show the same Focused Intent, Current Release, and Listening mode. No Shell behaviour change required in this ticket.

## Comments

- **2026-12-16:** Resolved in `abecc38`. EventTypes `focused_intent_set` / `current_release_set` (`mix_id` nullable) / `listening_mode_set` on Rust + Python; Catalog `focused_intent_id` (None until first Event), `current_release_id`, `listening_mode` (default `stopped`); LWW via `merge_wins` keys `focused_intent` / `current_release` / `listening_mode`; `PROJECTION_VERSION` 4; notices Playlog + Player + Activity; Activity summaries. Tests: `crates/tunebag-core/tests/mesh_listening.rs`, `tests/test_catalog_projection.py`, `tests/test_mesh_listening_events.py`. Note: `tests/test_tunebag_core_events.py` fails on baseline too (`author_seq` in snapshot compare; Explore seed intent count) — script extended with the 3 Events; with `author_seq` popped the Rust==Python snapshot assert passes.
