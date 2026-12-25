# 06: ListenAction for Focus / Skip-to / Play intent / resume

**What to build:** One Shell ListenAction module maps Focus intent, Skip-to, Play intent, resume, and Previous onto existing Device core verbs. Playlog and Player share Focus; drop the Focus optimistic empty-items wipe. Soft-first Skip stays SoftSkipPolicy, then hard `skip`.

**Blocked by:** 05 — retained_previous on playerState for ◀

**Status:** resolved

- [x] ListenAction owns Focus / Skip-to / Play intent / resume / Previous mapping
- [x] Playlog and Player Focus use the same path (no divergent optimistic wipe)
- [x] Focus optimistic empty Playlog wipe removed; hub refresh + core refuses suffice
- [x] Soft Skip remains SoftSkipPolicy before hard Skip
- [x] Row ▶ / toolbar Play intent / Previous behaviours match UI-ACTIONS and ADR-0017

## Comments

- Merged into `integrate/deepen-listen-architecture` as `f839756` (`merge: ticket 06 ListenAction`, `--no-ff`; ticket commit `e225d18`). Gist: `apps/shell/lib/playback/listen_action.dart` maps Focus / Skip-to / Play intent / resume / Previous; Playlog and Player share Focus; optimistic empty wipe removed.
- `flutter test`: 553 pass, 1 fail (`review_fix_test.dart` "sequences only for expanded intents"); the same test fails on `b9e75f6`, without this merge.
