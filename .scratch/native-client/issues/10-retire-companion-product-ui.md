# 10: Retire companion as product UI

**What to build:** Make the packaged Flutter Shell the default product UI. Keep `tunebag serve` and the companion available for development only; stop presenting the browser companion as the supported listener app.

**Blocked by:** 09 (Flutter surface parity)

**Status:** ready-for-agent

- [ ] Product docs / about / README point listeners at the Shell, not the browser companion
- [ ] Companion remains reachable via `serve` for developers
- [ ] No required everyday listener workflow exists only in the companion
