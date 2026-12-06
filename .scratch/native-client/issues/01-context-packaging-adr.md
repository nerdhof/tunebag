# 01: CONTEXT + packaging ADR

**What to build:** Domain vocabulary and a packaging ADR so Shell, Device capability, Device core API vs UI listener, Flutter-owned playback vs core-owned plan/cache, and dual-SKU `origin_fetch` are recorded before any Shell code. Companion stays documented as interim; product Shell does not use the UI listener.

**Blocked by:** None (can start immediately).

**Status:** ready-for-agent

- [ ] CONTEXT defines Shell and Device capability; UI listener / native-client wording matches Device core API for the product Shell
- [ ] Packaging ADR records Flutter Shell, playback split, FFI/core host with Python interim, dual SKU, and data-dir continuity
- [ ] Agents reading CONTEXT + ADR would not re-introduce companion-in-webview or Shell-over-HTTP as the product path
