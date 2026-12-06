# 01: CONTEXT + packaging ADR

**What to build:** Domain vocabulary and a packaging ADR so Shell, Device capability, Device core API vs UI listener, Flutter-owned playback vs core-owned plan/cache, and dual-SKU `origin_fetch` are recorded before any Shell code. Companion stays documented as interim; product Shell does not use the UI listener.

**Blocked by:** None (can start immediately).

**Status:** resolved

- [x] CONTEXT defines Shell and Device capability; UI listener / native-client wording matches Device core API for the product Shell
- [x] Packaging ADR records Flutter Shell, playback split, FFI/core host with Python interim, dual SKU, and data-dir continuity
- [x] Agents reading CONTEXT + ADR would not re-introduce companion-in-webview or Shell-over-HTTP as the product path

## Answer

Documented Flutter Shell packaging in `CONTEXT.md`, `docs/adr/0013-flutter-shell-packaging.md`, and aligned UI-ACTIONS / ADR-0011 wording; companion UI listener stays interim-only. Contract: `tests/test_native_shell_domain_docs.py`.

- Ticket: `ticket/native-client-01-context-packaging-adr` @ `320b772`
- Integrated on: `integrate/native-client` @ `14425f1` (merge commit)
