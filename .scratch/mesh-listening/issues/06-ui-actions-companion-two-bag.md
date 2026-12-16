# 06: UI-ACTIONS + companion parity + two-bag smoke

**What to build:** Product docs and companion paths match Focus intent / Play intent / advance / Previous semantics so they do not contradict CONTEXT; paired-Device smoke proves Focus, Current, Listening mode, and advances converge over Peer sync.

**Blocked by:** 02 — Focus intent + Playlog upcoming = Sequence; 03 — Play intent + Pause / Stop Listening mode; 04 — Advance — Mark played / natural end / Skip; 05 — Previous-restore from Playlog past

**Status:** resolved

- [x] `docs/UI-ACTIONS.md` verb matrix: Focus intent / Play intent replace Switch to intent / Play now conflation; Pause/Stop/Skip/Mark/Previous updated
- [x] Companion player/playlog controls do not advertise old semantics (parity or clearly dev-only)
- [x] Two-bag (or dual Device) automated/smoke: Focus on A → B upcoming; Play intent / advance on A → B Current/mode/past agree after sync
- [x] README / invoke matrix rows for new verbs; ADR-0017 linked from dogfood notes if needed

## Acceptance

A human (or two-bag proof) can Focus, Play intent, Skip, Mark played, Previous across two paired Rust (or Rust↔Python) Devices and see one shared Playlog Focus/Current/mode story. UI-ACTIONS matches CONTEXT for those verbs.

## Resolution

- `docs/UI-ACTIONS.md`: Focus intent / Play intent / Previous verbs, Pause / Stop / Skip / Mark played rewritten to mesh semantics, Skip delay language removed, new **Companion parity (dev-only)** section. README Playlog / Shell steps updated.
- Shell labels: Playlog dropdown = Focus intent, filter-row ▶ and Intents button = Play intent. Python companion keeps legacy transport, documented as dev-only (select tooltip says so); it projects but does not author mesh Events.
- Core README invoke matrix already carried `focusIntent` / `playIntent` / `previousRestore` / advance rows (verified; `invoke_matrix.rs` lists them).
- Two-bag proof: `crates/tunebag-core/tests/mesh_two_bag.rs` (two Rust bags: Focus → B upcoming; Play intent / Skip / Mark played / Previous → Current, mode, past agree; LWW Focus from B) and `tests/test_tunebag_core_two_bag_proof.py` (Rust Shell → Python Device sees Focus / Current / mode / past source Intent).
- Python parity: projection now carries `past_source_intents` + `skipped_at_by_mix` (dump / load / apply); `test_tunebag_core_events.py` fixture covers them and ignores Rust-only `author_seq`; stale Explore count, `test_tunebag_core_listen.py` shape / Playlog expectations, and golden parity (mesh keys Rust-only; `commitPendingSkips` legacy; mesh verbs Rust-only in the matrix check) updated.
