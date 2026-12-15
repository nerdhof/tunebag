## Agent skills

### Issue tracker

Issues live as markdown under `.scratch/<feature>/`. See `docs/agents/issue-tracker.md`.

### Triage labels

Default five roles: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: root `CONTEXT.md` + `docs/adr/`. See `docs/agents/domain.md`.

### Current product focus

macOS daily-driver stickiness on **`tunebag-core` (Rust)** is done (shell-dogfood 01 + 08). Android full SKU Rust host + laptop peer smoke is done (07 + 10, 2026-12-13). Peer-online FGS (shell-dogfood 13) is implemented and human-smokeable. Intents assignment display + device hours/coverage are usable; full Intent edit composer stays later. **Current focus:** Rust + Flutter **artist add/refresh** (listing ingest) — tracker [`.scratch/rust-artist-ingest/`](.scratch/rust-artist-ingest/). Rust origin-fetch ([`.scratch/rust-origin-fetch/`](.scratch/rust-origin-fetch/)), multi-device pack smoke (shell-dogfood 02), and ticket 11 NSD human smoke can finish in parallel. Not visual polish, not `artistDelete` / Intent composer chrome / Queue verbs. Desktop escape hatch: `TUNEBAG_CORE_BACKEND=python`. Prefer surgical fixes from dogfood; do not open a design/chrome-parity epic.
