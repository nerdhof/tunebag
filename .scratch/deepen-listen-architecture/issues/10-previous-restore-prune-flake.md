# 10: previous_restore / peer_yield `mix has no local file` flake

**Status:** resolved

## Cause

After Played / Skipped retire, Sequence fillup + `delete_retired_file_if_replaced` + async Cache fill pass-end prune treated sticky Playlog past like ordinary unassigned Files. The ◀ cushion protects only one Release; a later advance overwrites it. `check_restore` still requires `has_local`, so `previousRestore` refused intermittently (`mix has no local file`). Tests papered over this with `wait_fill_idle` + blob rewrite.

## Fix

- `unassigned_local_ids_to_prune`: do not prune sticky `played` / `skipped` (same class as Soft Reject keep).
- `delete_retired_file_if_replaced`: skip sticky Played / Skipped until `past_cleared`.
- CONTEXT Skipped bullet + regression tests (`sticky_past_survives_fill_prune_after_later_advance`, `mark_played_mix_id_keeps_file_for_previous_restore_after_fill`); drop peer_yield / legacy restore blob-rewrite hacks.

## Proof

`cargo test -p tunebag-core --test previous_restore --test peer_yield` × 30 → 30/30 on `integrate/architectural-consistency` after architectural-consistency 01–05.

## Residual risk

Sticky past Files accumulate until Previous-restore (`past_cleared`) or Soft→Hard Reject paths. Orphan (never Played/Skipped) Other still prunes. Disk pressure if a Device Marks many Releases Played without restoring — acceptable for v1; revisit if Cache chrome needs an explicit past-File budget.
