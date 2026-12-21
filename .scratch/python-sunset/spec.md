# Python Device full sunset

Status: ready-for-agent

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
| P4 Delete src/tunebag + pytest | ready-for-agent | after P2–P3 |
| P5 Docs + .scratch | ready-for-agent | ADR 0013/0014, AGENTS, CONTEXT, LATER, archive |

## Non-goals

- Shell visual polish
- Port every Python pytest to Rust
- Remove Android yt-dlp Python runtime
