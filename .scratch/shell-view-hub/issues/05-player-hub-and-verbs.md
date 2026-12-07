# 05: Player section via hub + Mark played / Stop / Seek / annotate gaps

**What to build:** Player metadata and annotate chrome follow **ShellViewHub** section applies; seekbar ticks stay Shell-local between notices. Wire missing Player verbs (Mark played, Stop, Seek, annotate gaps) through existing Device core so the Player job matches UI-ACTIONS for beta.

**Blocked by:** 03 (ShellViewHub facade + fake core)

**Status:** ready-for-agent

- [ ] Player section metadata refreshes from hub applies (title / transport flags / annotate state as applicable)
- [ ] Seekbar continues local ticks without Catalog remount storms
- [ ] Mark played, Stop, and Seek invoke Device core with product signal rules
- [ ] Annotate kit gaps on Player closed where UI-ACTIONS requires them
- [ ] Tests at Device core client / hub seam for the new Player verb paths
