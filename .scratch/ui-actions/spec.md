Status: wontfix

# UI actions — companion interaction contract

Implement the locked companion UI action semantics against the running agent.

**Canonical docs (already landed):**

- Root `CONTEXT.md` — Soft/Hard Rejected, Catalog Rate, Reject confirm-click
- `docs/UI-ACTIONS.md` — surface jobs, verbs, matrix, reactivity
- `docs/adr/0007-reject-confirm-and-soft-window.md`

Tickets under `issues/` are tracer-bullet vertical slices. Prefactor and the view-notice/refresh contract come first; annotate parity, Reject redesign, and Intent/Cache verb cleanup follow.

## Answer

Product UI is Flutter Shell; Python companion removed in python-sunset. No further companion chrome parity.
