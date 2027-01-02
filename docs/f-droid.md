# F-Droid — full SKU (maintainer notes)

In-repo readiness for listing Tunebag’s **full** Android Shell on F-Droid.
This is not an upstream `fdroiddata` submission.

## App identity

| Field | Value |
|-------|--------|
| Application id | `dev.tunebag.shell` |
| Display name | Tunebag |
| Source license | **GPL-3.0-or-later** ([`LICENSE`](../LICENSE)) |
| Flavor | **full** (`origin_fetch` on) |
| ABI | **arm64-v8a only** |

Restricted Play-oriented id `dev.tunebag.shell.store`, Play signing, and AAB
builds are **out of scope** for this F-Droid path.

## Build recipe (align with CI)

Pinned in [`.github/workflows/release.yml`](../.github/workflows/release.yml):

- Flutter **3.50.1** (stable)
- JDK **17**
- Android NDK **27.0.12077973**
- Rust target `aarch64-linux-android`

From a clean checkout:

```bash
# NDK / SDK as above; rustup target aarch64-linux-android
export ANDROID_NDK_HOME=…/ndk/27.0.12077973
FLAVOR=full VERSION=0.1.0 ./scripts/package_apk_android.sh
# → dist/tunebag-shell-android-full-0.1.0.apk
```

The packaging script:

1. Builds/stages `libtunebag_core.so` via [`scripts/build_tunebag_core_android.sh`](../scripts/build_tunebag_core_android.sh)
2. Stages the pinned yt-dlp zipapp via [`scripts/bundle_ytdlp_android.sh`](../scripts/bundle_ytdlp_android.sh) (**network at build**)
3. Runs `flutter build apk --release --flavor full`

More packaging detail: [`apps/shell/android/README.md`](../apps/shell/android/README.md).
Third-party notices: [`docs/THIRD_PARTY.md`](THIRD_PARTY.md).

## Network at build time

- GitHub release download of **yt-dlp** (version + SHA-256 pinned in `bundle_ytdlp_android.sh`)
- Maven Central: **youtubedl-android** AAR (prebuilt bionic Python + QuickJS `.so`s)
- Pub/crates as for any Flutter + Rust NDK build

F-Droid recipes should pin the same Flutter/NDK versions and treat the yt-dlp
checksum as part of reproducibility.

## Signing

Local and CI “release” APKs use **debug signing** until a store keystore exists.
F-Droid rebuilds and re-signs; that is expected.

## AntiFeatures / reviewer notes

Expect at least:

- **Network** — LAN peer sync, HTTPS origin fetch (full SKU), camera for pairing QR only (no analytics SDKs).

Origin download uses **yt-dlp** (YouTube / SoundCloud residual) plus native HTTP for
other platforms. Reviewers should treat that as intentional full-SKU capability,
not a hidden tracker. No Firebase, Crashlytics, or Google Play Services in the
app Gradle graph; pairing QR uses **flutter_zxing** (zxing-cpp), not ML Kit.

## Non-goals

- Submitting the F-Droid metadata MR from this repo alone
- Hosting a privacy-policy URL
- Shipping the restricted `.store` application id on F-Droid
- Play Console / AAB pipeline
