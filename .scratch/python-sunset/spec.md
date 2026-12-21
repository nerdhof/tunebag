# Python Device full sunset

Status: resolved

## Goal

Remove the entire Python Device stack. Product path is Flutter Shell + `tunebag-core` (Rust) only. Keep Android yt-dlp libpython (not Device core).

## Snapshot

- Tag: `pre-python-sunset`
- Archive branch: `archive/pre-python-sunset`
- Work branch: `chore/python-sunset`

## Phases

| Phase | Status | Notes |
|-------|--------|-------|
| P0 Snapshot | resolved | tag + archive branch |
| Blockers | resolved | drop golden Python oracle; Rust↔Rust `peer_wire_two_bag` |
| P1 Companion UI | resolved | static/ + create_ui_app gone; brand under apps/shell/brand |
| P2 Stop shipping CPython | resolved | bundle_python_* + release.yml |
| P3 Remove embed | resolved | python_embed + Rust-only backend |
| P4 Delete src/tunebag + pytest | resolved | package + tunebag pytest gone |
| P5 Docs + .scratch | resolved | ADR 0013/0014, AGENTS, CONTEXT, LATER, archive |

## Answer

Full sunset landed on `chore/python-sunset`. Packaged Shell is Rust-only; companion UI and `src/tunebag` removed. Interop proof: `crates/tunebag-core/tests/peer_wire_two_bag.rs`. Rollback: tag `pre-python-sunset` / branch `archive/pre-python-sunset`.
