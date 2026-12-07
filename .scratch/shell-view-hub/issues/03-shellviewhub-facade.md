# 03: ShellViewHub facade + fake core (soft/hard/pending/patch)

**What to build:** A **ShellViewHub** module the Shell can subscribe to: on section-id push it pulls Device-owned section DTOs; applies **soft** vs **hard** strength; holds pending for Rate / Reject / Un-reject / Drop; supports Cache **patch** without clearing pending; soft + focused editor stays pendingOnly. Fake Device core client drives unit tests. Product tabs need not fully cut over yet.

**Blocked by:** 02 (Device core section-id push)

**Status:** resolved

- [x] Soft bus intake refetches and soft-applies without requiring a user mutation
- [x] Successful mutation path can request hard apply and clears that section’s pending
- [x] Soft + focused editor does not full-remount (pendingOnly / equivalent)
- [x] Pending for Rate / Reject / Un-reject / Drop; invoke failure drops that pending
- [x] Cache patch updates confirmed Cache without clearing pending
- [x] Facade tests use a fake Device core client (no device required)

## Answer

**Shipped.** `apps/shell/lib/view_hub/shell_view_hub.dart` — `ShellViewHub(core, isEditorFocused)`: `attach()` subscribes to `DeviceCoreClient.sectionNotices()`; each pushed section id (`mixes|playlog|intents|peers|cache|activity|pairing_session|player`, ids only) → coalesced pull of that section's Device snapshot invoke → `applySection(strength: soft)`. Surfaces use `view(section)` / `subscribe(section, entityId?)` (events carry `cause` = pending|replaceSoft|replaceHard|patch and `paint` = full|pendingOnly). `runMutation` / `runPending` do the hard path: invoke → hard refresh of named sections (clears that section's pending); invoke failure drops that one pending entry and rethrows. Pending keyed `(section, entityId, verb)` for rate/reject/unreject/drop. Fetch coalescing per section (overlap → one follow-up pull; hard beats soft; a hard request during an in-flight soft pull always refetches). Pull/malformed-push failures go to `hub.errors`; confirmed state untouched.

**Notice subscription (02 gap).** Dart: `DeviceCoreClient.sectionNotices()` (EventChannel `dev.tunebag/device_core/notices`, `section_notice.dart` parses `{"section": id}`, malformed → stream error). Native: CPython embed exports `tunebag_python_bridge_subscribe_notices/unsubscribe_notices` (C trampoline → `bridge_subscribe_notices`); macOS Swift (`FlutterEventChannel`, `DispatchQueue.main.async`), Linux (`FlEventChannel` + `g_idle_add`), Windows (`EventChannel` + `PostMessage` to top-level window via window-proc delegate), Android (`EventChannel` + main `Handler`; Chaquopy embed is still a placeholder so it reports `NOTICES_FAILED`), iOS stub (reports `NOTICES_FAILED`), Rust backend (throws, no notice export). `FakeDeviceCoreClient` gained `emitSectionNotice`, `emitNoticeError`, `snapshotHooks` (per-section override/delay/fail), `snapshotPulls`, `intentSummaries`, playlog/player intent recorders.

**Ambiguities settled.**
- *Cache patch*: no push payload. A soft `cache` notice pulls `cacheSnapshot`; if confirmed Cache exists and the in-flight `downloads` mix-id set is non-empty and unchanged from the confirmed one → `patchSection` (shallow top-level merge, pending kept). Download start/end (set changed / idle / first pull) or any hard refresh → full replace. Public `patchSection` also exists. Mirrors companion `refreshFilesNow` (progress-only soft → patch, else apply).
- *Soft clear-on-apply*: matches companion `applySection`: soft **and** hard both clear that section's pending (spec #39); only paint differs. Soft + `isEditorFocused(section)` → `paint: pendingOnly` (confirmed still updated, no remount); hard always `full`. Known tradeoff (from notes): a Peer soft notice can clear an in-flight Rate's pending before its hard apply — accepted for beta parity; tested explicitly.
- *Player/Playlog scope*: hub field `playbackIntentId`; playlog falls back to first Intent (empty `{}` if none), player passes null → Device default.
- *Failed refresh after a committed write*: pending stays until next apply (the write did commit); error on `hub.errors`.

**Not done / deliberately left.** No tab cutover (04–06); hub is not instantiated in `main.dart` yet (nothing consumes it; first surface ticket should construct + `attach()` after `core.start` and re-`attach()` after a core restart — host ends the subscription on `stop`). Activity poll untouched. Rust `tunebag-core` push not implemented. Linux/Windows/Android/iOS native code is unbuilt here (no toolchains) — review carefully.

**Verification.** `flutter test` (68 pass; new `shell_view_hub_test.dart` 29 cases, `section_notice_test.dart` incl. EventChannel mock). `swiftc -typecheck` of macOS + Rust bridge + plugin against FlutterMacOS.xcframework; `clang++ -fsyntax-only` of `PythonEmbed.mm` / `python_embed.cc`. `tests/test_python_embed_notice_push.py` builds the shipped embed + C harness against real CPython and asserts ids-only notices cross and unsubscribe stops them; `tests/test_shell_notice_channel_contract.py` (channel declared per host, thread-hop present); existing 02/docs/packaging contract suites green.

Branch: `ticket/shell-view-hub-03-shellviewhub-facade` · tip `877e87aa7c800f7fee1b3621d7692d4a1aaffcf3` (based on `integrate/shell-view-hub` @ `a237be3`, already up to date) · worktree `/Users/wabu/pro/tunebag-wt-svh-03`
