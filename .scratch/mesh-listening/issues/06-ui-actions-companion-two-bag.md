# 06: UI-ACTIONS + companion parity + two-bag smoke

**What to build:** Product docs and companion paths match Focus intent / Play intent / advance / Previous semantics so they do not contradict CONTEXT; paired-Device smoke proves Focus, Current, Listening mode, and advances converge over Peer sync.

**Blocked by:** 02 — Focus intent + Playlog upcoming = Sequence; 03 — Play intent + Pause / Stop Listening mode; 04 — Advance — Mark played / natural end / Skip; 05 — Previous-restore from Playlog past

**Status:** ready-for-agent

- [ ] `docs/UI-ACTIONS.md` verb matrix: Focus intent / Play intent replace Switch to intent / Play now conflation; Pause/Stop/Skip/Mark/Previous updated
- [ ] Companion player/playlog controls do not advertise old semantics (parity or clearly dev-only)
- [ ] Two-bag (or dual Device) automated/smoke: Focus on A → B upcoming; Play intent / advance on A → B Current/mode/past agree after sync
- [ ] README / invoke matrix rows for new verbs; ADR-0017 linked from dogfood notes if needed

## Acceptance

A human (or two-bag proof) can Focus, Play intent, Skip, Mark played, Previous across two paired Rust (or Rust↔Python) Devices and see one shared Playlog Focus/Current/mode story. UI-ACTIONS matches CONTEXT for those verbs.
