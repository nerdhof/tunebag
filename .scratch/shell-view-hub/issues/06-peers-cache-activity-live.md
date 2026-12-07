# 06: Peers / Cache / Activity live via ShellViewHub

**What to build:** Peers, Cache, and Activity tabs drop timer/pull-only freshness and paint from **ShellViewHub**. Existing verbs (pair/confirm/unpair/Sync, Metered, Fill all, etc.) keep working on live sections; Cache patch feeds Cache (and Playlog download cells where already shown).

**Blocked by:** 03 (ShellViewHub facade + fake core)

**Status:** resolved

- [x] Activity no longer depends on periodic poll once section push + hub apply work
- [x] Peers and pairing_session update from hub soft/hard applies
- [x] Cache updates from replace and patch; Metered / Fill all still work
- [x] Sync remains Event-log exchange, not a fake reload-UI control
- [x] Hub/client tests cover live intake for these sections; no long-lived dual refresh path on cut-over tabs

## Answer

Peers, Cache, and Activity now paint from **ShellViewHub** via small controllers (`PeersController`, `CacheController`, `ActivityController`; `ChangeNotifier`s over `hub.subscribe` / `hub.view`). Pages take `hub` (inject for tests); first mount hydrates only when the hub has no snapshot yet.

- **Activity:** `Timer.periodic(8s)` and pull-to-refresh removed; entries come from `activity` section applies.
- **Peers / pairing_session:** both sections paint from hub soft (bus) and hard (mutation) applies. Offer / Join / Confirm (incl. waiting → trust refresh) / Unpair use `hub.runMutation` with hard intake of `peers` + `pairing_session`. The manual Refresh button is gone (candidates and peers arrive by notice). The hub's `pairing_session` pull now requests `includePin: true` (own-device chrome; DTO stays in-process). **Sync catalog** stays `syncCatalog` (Event-log exchange) with no UI reload.
- **Cache:** replace + patch from the hub (progress patches without clearing pending). **Metered** toggle and **Fill all** keep working and hard-apply `cache`. Supply headline + Metered flag are re-read (coalesced) after each Cache apply since they are outside the Cache DTO. Loading rows show a % from `downloaded_bytes` / `total_bytes`.
- **Fix:** idle Cache tab crashed on `MaterialBanner` with empty `actions` (Flutter assertion); now always has one action.
- **Tests:** `apps/shell/test/live_surfaces_test.dart` (controllers + page smoke on the fake core); fake gained metered / sync / fill / includePin recording. `flutter test`: 89 passed.
- **Not done / out of scope (at ticket close):** Playlog download progress chrome (later: shell-dogfood 03 — MB label + bar from Cache patch). `main.dart` bootstrap only adds a minimal `ShellViewHub` construct + `attach` + pass-through for ticket 04 to reconcile.
