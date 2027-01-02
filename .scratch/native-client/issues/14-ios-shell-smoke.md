# 14 smoke — Restricted dogfood IPA (human)

Prerequisite: Xcode + iPhone (free personal team is fine). `v*` IPA CI is parked until Apple Developer Program secrets exist.

## Steps (Xcode)

1. `SCHEME=Restricted ./scripts/ci_prepare_shell_ios.sh` and `RELEASE=1 ./scripts/bundle_tunebag_core_ios.sh`
2. Open `apps/shell/ios/Runner.xcworkspace`, select your device, Run (personal team signing OK).
3. Launch Tunebag — Device core **`start` succeeds** (no stub / `START_FAILED`).
4. Confirm Restricted SKU: store bundle id; Cache / capabilities show `origin_fetch == false`.
5. On a full Peer (macOS Shell): Offer to pair → show QR.
6. On iPhone: scan QR → confirm SAS → Sync → fill receives files → play from Playlog (foreground OK; audio background optional).

## IPA / CI (later)

```bash
RELEASE=1 VERSION=0.1.0 SCHEME=Restricted ./scripts/package_ipa_ios.sh
```

Needs paid team signing. Re-enable `.github/workflows/release.yml` `ios` job (`if: false` → on, add back to `release.needs` + artifact files) after secrets are set.
