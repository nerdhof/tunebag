## Agent skills

### Issue tracker

Issues live as markdown under `.scratch/<feature>/`. See `docs/agents/issue-tracker.md`.

### Triage labels

Default five roles: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: root `CONTEXT.md` + `docs/adr/`. See `docs/agents/domain.md`.

### Current product focus

macOS daily-driver stickiness on **`tunebag-core` (Rust)** is done (shell-dogfood 01 + 08). Next: Android full SKU hosts the same crate (ticket 07), then multi-device pack smoke (ticket 02). Not visual polish, not a full Device rewrite beyond the green slice. Desktop escape hatch: `TUNEBAG_CORE_BACKEND=python`. Tracker: `.scratch/shell-dogfood/`. Prefer surgical fixes from dogfood; do not open a design/chrome-parity epic.
