# 10: Retire companion as product UI

**What to build:** Make the packaged Flutter Shell the default product UI. Keep `tunebag serve` and the companion available for development only; stop presenting the browser companion as the supported listener app.

**Blocked by:** 09 (Flutter surface parity)

**Status:** resolved

- [x] Product docs / about / README point listeners at the Shell, not the browser companion
- [x] Companion remains reachable via `serve` for developers
- [x] No required everyday listener workflow exists only in the companion (documented Shell gaps below)

## Answer

README / CONTEXT / ADR-0013 / `docs/UI-ACTIONS.md` / `docs/DEMO.md` / `apps/shell/README.md` reframe the packaged **Flutter Shell** as the default listener app; `tunebag serve` + browser companion are **development** only. `about.html` / `about.js` and `cli.py` serve help match. Shell gaps (companion screenshots, no relay) are called out explicitly.

**Proven in repo (pytest):** `tests/test_native_shell_domain_docs.py` — Shell-before-serve README order, CONTEXT boundaries dev companion, ADR rejects Shell-over-HTTP, UI-ACTIONS scopes listener contract to companion, CLI serve help text.

**Not verified in this ticket:** fresh Shell marketing screenshots; end-user install smoke on each SKU.

Tests: `tests/test_native_shell_domain_docs.py`.
