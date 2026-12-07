# 03: Targeted Shell interaction density

**What to build:** After dogfood names gaps (tickets 01–02), promote **one** deferred companion interaction-density item at a time—not visual redesign, not full chrome parity. Candidates below; pick the one that hurt daily use most (or one LATER packing feature instead—see spec).

**Blocked by:** 01

**Status:** resolved

- [x] Dogfood names which gap hurts most (or confirms none yet)
- [x] Exactly one density item (or one LATER packing feature) chosen and filed as its own ready-for-agent issue with one acceptance
- [x] No visual identity redesign opened under this ticket
- [x] No full companion gesture/chrome parity bundle

## Answer

**Chosen:** Playlog Cache progress cells (candidate 1) — dogfood already sticky enough that live fill chrome on Playlog mattered more than Queue gestures or Player fold.

**Shipped on Shell:** downloading Playlog rows paint companion-style `← N.N MB` (or `← …`) plus a determinate/indeterminate progress bar, driven by hub Cache `downloads` patches (and playlog `loading` row bytes when no download entry yet). Cached / Soft Rejected rows can show size beside the glyph. Controller fields: `isDownloading`, `progressLabel`, `downloadPercent`, `downloadedBytes` / `totalBytes`.

**Not done (still candidates if dogfood names them later):** Queue front/back affordances; Player space / fold; hover/swipe parity bundle.

**Proof:** `flutter test test/review_fix_test.dart test/playlog_controller_test.dart` (progress patch + loading-row fallback + widget bar).

## Candidates (promote only when named)

1. ~~**Playlog Cache progress cells**~~ — done (this ticket).
2. **Queue front/back affordances** — if Catalog queue is awkward on touch/desktop.
3. **Player space / fold** — only if the first viewport feels cramped while listening.

Still not: hover Queue halves, swipe confirm chips, sticky −2 home, player soft-fold as a parity bundle; pretty UI; brand redesign.
