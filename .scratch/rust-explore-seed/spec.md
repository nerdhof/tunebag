Status: ready-for-human

# Rust Explore / default Intent seed

## Problem Statement

Python seeds an Explore Intent on first durable boot when the Event log is empty (`seed_default_intents_if_empty`). Rust deliberately skipped this in the green slice: a fresh bag stays empty until Sync from a Peer. Lone Rust installs (new laptop, phone without a Peer yet, or origin-capable full SKU packing alone) have no Intent, no Assignments, and nothing to fill or play until a Peer supplies Catalog.

## Solution

Port Explore seed into `tunebag-core` on empty-log first boot (same Intent id / tags / distribution / seed / default device hours as Python). Keep idempotent for non-empty logs. Document that Sync remains the multi-device path; seed only bootstraps a lone bag.

## User Stories

1. As a listener on a fresh full-SKU Rust bag, I want Explore created so I can assign hours and fill without first pairing.
2. As a Device with an existing Event log, I want seed to be a no-op so Sync / Peer Catalog is not overwritten.
3. As a restricted SKU without origin, I still want Explore present so Peer fill has an Intent once Releases arrive.

## Implementation Decisions

- Tracker: this directory; ticket `01`.
- Match Python: `Explore`, `UNTAGGED_TAG`, `EXPLORE_DISTRIBUTION`, `EXPLORE_SEED`, `EXPLORE_INTENT_ID`, default budget hours for this device.
- Call site: Rust host start / fresh bag path (Python: `device_shell_host` / CLI after agent construct).
- Green-slice story that said “empty Catalog, no Explore” is superseded for product bags.

## Testing Decisions

- Unit / fresh_bag: empty log → Explore present; non-empty → unchanged.
- `invoke_matrix` / README “Not ported” row removed.
- Human smoke: wipe/new data dir → open Shell → Intents shows Explore with this device’s hours.

## Out of Scope

- Seeding Releases / artists (still ingest or Sync)
- Replacing Sync as the mesh Catalog source
- Intent composer chrome
