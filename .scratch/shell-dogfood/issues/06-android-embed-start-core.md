# 06: Android Chaquopy embed + start-core

**What to build:** Wire Chaquopy so a sideloadable **full** Shell APK (`dev.tunebag.shell`) can start Device core in-process (plus section-id notice push). Unblocks multi-device pack smoke (ticket 02). Parallel to macOS daily-driver (ticket 01)—not a platform epic ahead of sticky listen.

**Blocked by:** —

**Status:** ready-for-human

- [x] Chaquopy applied in `apps/shell/android` with pip from staged lean runtime (no `[dev]`)
- [x] `PythonHostBridge` implements embed, `bridge_*`, and `subscribeNotices` (EventChannel path)
- [x] Packaging contracts assert Chaquopy wiring + lean bundle script (no APK in CI)
- [x] Android README primary smoke matches start-core bar
- [ ] Human: `./scripts/package_apk_android.sh` → sideload `dist/tunebag-shell-android-full.apk` on arm64
- [ ] Human Q4 smoke: cold start + bag identity + Playlog/Cache paint + `origin_fetch == true` + notices live

## Acceptance

Agent lands embed wiring + contracts + docs. Human builds the full APK (debug signing, arm64-v8a) and confirms Device core starts: identity present, Playlog/Cache surfaces paint, Cache tab shows `origin_fetch` on, section notices flow after a mutation. MediaSession / Peer meet / restricted SKU are follow-ons (not this ticket).

## Working notes

- Native/wheel pain: surgical trim/pin with clear `START_FAILED` — no Rust cutover; full SKU keeps `origin_fetch` on.
- Do not finalize Python while the media foreground service may be playing.
- Dogfood 02 stays blocked on 01 + this ticket.
