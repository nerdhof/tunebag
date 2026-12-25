# 04: SoftSkipPolicy module

**What to build:** Soft Skip target selection, arm window, chip chrome, and the early-playback playhead-flush suppression / sticky bookmark merge live in one Shell SoftSkipPolicy module. Player seekbar and bar consume chrome / invoke seek; they do not own the policy constants.

**Blocked by:** None (can start immediately)

**Status:** resolved

- [x] SoftSkipPolicy owns soft target, arm, chrome, and 10s flush suppression
- [x] Soft-first Skip then hard Skip → sticky **Skipped** behaviour unchanged (UI-ACTIONS)
- [x] Seekbar / bar no longer duplicate Soft Skip window / snap policy
- [x] Tests exercise SoftSkipPolicy without requiring the full Player widget tree for policy cases

## Comments

- Merged into `integrate/deepen-listen-architecture` as `60d1be5` (merge of `94c9ec2`): SoftSkipPolicy module owns target/arm/chrome/flush; thresholds unified at 1.0s/10s.
