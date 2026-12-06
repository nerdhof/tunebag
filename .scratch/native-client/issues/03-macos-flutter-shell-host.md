# 03: macOS Flutter Shell host + bag + lifecycle

**What to build:** A Flutter macOS Shell process that starts the Device core host in-process against `~/.tunebag/<name>/` (one primary Device name by default), with no product Shell HTTP/SSE. Closing the window leaves core alive; quitting the app tears core down cleanly.

**Blocked by:** 02 (Device core API façade)

**Status:** ready-for-agent

- [ ] Shell launches and Device core is alive against the existing bag layout without opening a browser
- [ ] Shell does not use the UI listener for product control
- [ ] Window close keeps core running; app quit stops core
- [ ] Default install uses one Device identity (multi-instance remains a `serve`/dev concern)
