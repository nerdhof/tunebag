Status: resolved

# Defer Rejected fillup

`CatalogChange::Rejected` uses `defer_fillup_all` like Retired. UI-ACTIONS / CONTEXT updated. Tests in `deferred_fillup.rs` for `rejectAndContinue` / `mixReject`.

## Answer

Rejected fillup is off the verb reply path when the runner is live; inline tests still fall back to `commit_fillup_all` + `request_fill`.

## Comments
