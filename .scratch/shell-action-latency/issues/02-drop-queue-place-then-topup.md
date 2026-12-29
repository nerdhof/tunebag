Status: resolved

# Drop / Queue place then top-up

`place_drafts` appends durable place `SEQUENCE_BUILT` / assignments on the verb. `schedule_fill_only` tops up budgets + prune in the background. `after_retire_fillup` only attempts File retire for Played / Skipped ids.

## Answer

`sequence_committer::place_then_topup`; deferred tests `drop_places_then_tops_up_in_the_background` / `queue_places_then_tops_up_in_the_background`.

## Comments
