# 02: Device core API + origin_fetch + playable path + signal report

**What to build:** An in-process Device core façade the Shell will call: expose `origin_fetch` capability, hand out playable local File paths for assigned Releases, and accept playhead / Played / Skip reports into the same Event/Catalog rules as today. Python may implement the façade; `tunebag serve` and the companion UI listener keep working unchanged.

**Blocked by:** 01 (CONTEXT + packaging ADR)

**Status:** ready-for-agent

- [x] Core API can return a playable local path (or clear not-ready) for the current/requested Release without going through HTTP
- [x] Reported playhead / Played / Skip produce the same Catalog/Event outcomes as the existing player path
- [x] `origin_fetch` off skips origin attempts while Peer fill and Catalog sync still work
- [x] Tests sit on the Device core API / capability seams; companion/`serve` still pass
