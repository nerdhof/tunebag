## Agent skills

### Issue tracker

Issues live as markdown under `.scratch/<feature>/`. See `docs/agents/issue-tracker.md`.

### Triage labels

Default five roles: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: root `CONTEXT.md` + `docs/adr/`. See `docs/agents/domain.md`.

### Current product focus

macOS daily-driver stickiness on **`tunebag-core` (Rust)** is done (shell-dogfood 01 + 08). Android full SKU Rust host + laptop peer smoke is done (07 + 10, 2026-12-13). Peer-online FGS (shell-dogfood 13) is implemented and human-smokeable. Artist add/refresh ([`.scratch/rust-artist-ingest/`](.scratch/rust-artist-ingest/)), origin-fetch, origin-cookie-sync, and cache-presence-events are done/tested. Intents assignment display + device hours/coverage are usable; full Intent edit composer stays later. Catalog Queue ([`.scratch/rust-catalog-queue/`](.scratch/rust-catalog-queue/)), Explore seed ([`.scratch/rust-explore-seed/`](.scratch/rust-explore-seed/)), and `artistDelete` ([`.scratch/rust-artist-delete/`](.scratch/rust-artist-delete/)) are **implemented in core + Shell** — **current focus** is human smoke / dogfood on those, plus multi-device pack smoke (shell-dogfood 02), ticket 11 NSD human smoke, Linux/Windows Rust Shell human smoke (shell-dogfood 14; CI publishes x64 tar.gz/zip on `v*`), and **iOS Restricted** Xcode/device smoke (native-client 14; `v*` IPA CI parked until Apple Developer secrets). Not visual polish / Intent composer chrome / App Store ship. Packaged Shell is **Rust-only** (Python Device / companion sunset done: [`.scratch/python-sunset/`](.scratch/python-sunset/)). Prefer surgical fixes from dogfood; do not open a design/chrome-parity epic.
