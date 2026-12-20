Status: resolved

# Journal hold — defer snapshot flush

Port Python `CatalogJournal.hold()` to Rust `Journal`: nest depth; defer `flush_snapshot` until outermost exit when dirty. Wrap `with_listen` / multi-append paths so Skip / Mark played / fillup flush once.

## Answer

`Journal::hold` + `hold_depth` defer `flush_snapshot`. `with_listen` and `with_catalog_listen` wrap the verb. Unit test `hold_batches_snapshot_writes_across_appends`.

## Comments
