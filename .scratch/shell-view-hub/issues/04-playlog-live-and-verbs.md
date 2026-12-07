# 04: Playlog live + UI-ACTIONS verb close

**What to build:** Playlog becomes the beta daily surface: paints from **ShellViewHub** (live on section notices), with annotate kit, Drop on upcoming, Queued Intent + Play now, and Soft/Hard Rejected visibility per UI-ACTIONS. Manual refresh-only / stale Playlog is gone for this surface. Companion hover/swipe chrome deferred.

**Blocked by:** 03 (ShellViewHub facade + fake core)

**Status:** ready-for-agent

- [ ] Playlog updates from hub soft/hard applies (no reliance on manual refresh for Peer/local Catalog changes)
- [ ] Rate / Tag / Reject (confirm) / Un-reject on Playlog rows
- [ ] Drop from sequence on upcoming (with pending greying via hub)
- [ ] Queued Intent select + Play now
- [ ] Soft/Hard Rejected visibility rules honored on Playlog in-window rows
- [ ] Controller/hub-level tests (or core-client fakes) cover the verb + refresh path; widget e2e not required as merge gate
