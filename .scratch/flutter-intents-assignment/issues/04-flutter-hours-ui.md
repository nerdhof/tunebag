# 04: Flutter assignment hours UI + expiresAt

**What to build:** Per-device hours rows with coverage labels; add/edit/remove hours; wire `expiresAt` on `intentSetHours`.

**Blocked by:** 01, 02, 03

**Status:** resolved

- [x] Dart API/channel/fake accept optional `expiresAt` on `intentSetHours`
- [x] Controller parses `coverage` + `devices`; setHours / removeHours mutations
- [x] IntentsPage shows assignment rows + hours editor; keep existing thin verbs + Sequence Drop
- [x] Widget/controller tests for paint and hard-refresh

## Answer

Flutter hours rows + coverage labels, add/edit/remove hours, `expiresAt` on channel; `intents_assignment_test.dart` green.
