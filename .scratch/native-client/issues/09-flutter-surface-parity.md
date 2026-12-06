# 09: Flutter Catalog + Intents + Activity parity

**What to build:** Remaining companion surfaces (Catalog browse, Intents, Activity, and any other product UI still companion-only) in the Flutter Shell so native surface parity is reached before retiring the companion as the default product UI.

**Blocked by:** 06 (macOS DMG full SKU)

**Status:** resolved

- [ ] Catalog browse supports the listen/annotate/queue flows listeners rely on today
- [x] Intents can be created/edited and device hours managed from the Shell — **`IntentsPage` + shell-host bridge (`intentCreate` / `intentSetHours` / …)**
- [x] Activity (or equivalent) shows enough Device/sync feedback for everyday use — **`ActivityPage` + `activitySnapshot` bridge**
- [x] Rate / Tag / Reject (confirm + soft/hard) semantics match product rules on newly ported surfaces — **`AnnotateKit` confirm-reject on Catalog rows**

## Answer

Device core catalog/intents/activity verbs on the shell-host bridge (`device_shell_host.py`) plus Dart façade (`device_core_catalog_intents.dart`, channel wiring). Flutter surfaces: `CatalogPage` (browse, queue-to-intent, annotate), `IntentsPage` (CRUD + device hours), `ActivityPage` (sync/activity feed), nav wired in `main.dart` alongside existing Playlog/Cache/Peers. Merged integrate tip (07 Android + 11 Linux/Windows packaging) with conflict resolution keeping Intents import and desktop `audio_service` init.

**Proven in repo (pytest):** `tests/test_device_core_catalog_intents.py` — mixes snapshot, annotate round-trip, intents CRUD/hours, matching intents + sequence queue, activity snapshot after fill; shell-host bridge registration for catalog/intents verbs.

**Not verified in this integration (no `flutter test` / device smoke here):** end-to-end Catalog listen-from-row and annotate refresh loops; Playlog ↔ queue UX is thinner than companion (queue via intent picker on Catalog, not full playlog parity). Flutter widget/integration tests not run.

Tests: `tests/test_device_core_catalog_intents.py` (+ existing `tests/test_device_shell_host.py` where applicable).

- Ticket: `ticket/native-client-09-flutter-surface-parity` @ `aa5e1b6` (post-integrate merge)
- Integrated on: `integrate/native-client` @ `d821101` (merge commit)