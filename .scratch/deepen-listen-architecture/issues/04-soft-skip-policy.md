# 04: SoftSkipPolicy module

**What to build:** Soft Skip target selection, arm window, chip chrome, and the early-playback playhead-flush suppression / sticky bookmark merge live in one Shell SoftSkipPolicy module. Player seekbar and bar consume chrome / invoke seek; they do not own the policy constants.

**Blocked by:** None (can start immediately)

**Status:** ready-for-agent

- [ ] SoftSkipPolicy owns soft target, arm, chrome, and 10s flush suppression
- [ ] Soft-first Skip then hard Skip → sticky **Skipped** behaviour unchanged (UI-ACTIONS)
- [ ] Seekbar / bar no longer duplicate Soft Skip window / snap policy
- [ ] Tests exercise SoftSkipPolicy without requiring the full Player widget tree for policy cases
