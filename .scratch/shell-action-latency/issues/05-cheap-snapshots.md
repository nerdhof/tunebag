Status: resolved

# Cheap snapshot reads

Remove Soft→Hard `commit_reject_file_deletes` from `mixesSnapshot` and `playlog` reads. `artists_snapshot` counts mixes in one O(n) pass.

## Answer

Fill pass / Sync / annotate still sweep Soft→Hard. Annotate test asserts reads do not delete.

## Comments
