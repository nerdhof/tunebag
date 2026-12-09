## Agent skills

### Issue tracker

Issues live as markdown under `.scratch/<feature>/`. See `docs/agents/issue-tracker.md`.

### Triage labels

Default five roles: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: root `CONTEXT.md` + `docs/adr/`. See `docs/agents/domain.md`.

### Current product focus

Dogfood reliability of the Shell listen + pack loop on **`tunebag-core` (Rust)** after the green slice ([ADR-0014](docs/adr/0014-rust-device-core-shell-host.md), `.scratch/rust-core-green-slice/`, shell-dogfood 08) — not visual polish, platform expansion, or a full Device rewrite beyond that slice. Start with ticket 01 (daily-driver reliability) on Rust; `TUNEBAG_CORE_BACKEND=python` is the escape hatch. Tracker: `.scratch/shell-dogfood/`. Prefer surgical fixes from dogfood; do not open a design/chrome-parity epic.
