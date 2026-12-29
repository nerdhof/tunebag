# 05: Shell Discover tab

**What to build:** Nav destination + Discover page with FocusToolbar search, platform toggles, hit list, Add via `artistsAdd`.

**Blocked by:** 02

**Status:** resolved

- [x] `kShellNavItems` Discover (`Icons.search`) after Catalog; heavy-refresh keyed by label
- [x] `discover_page` + controller; Dart `artistsSearch` channel
- [x] originFetch disabled empty state
- [x] Add → `artistsAdd`; busy snackbar; In catalog when URL in snapshot
- [x] Widget / controller tests

## Acceptance

Full SKU: search → hits → Add. Restricted: disabled copy. Nav order stable; Cache still heavy-gated.
