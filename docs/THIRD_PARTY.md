# Third-party notices (Tunebag)

Tunebag itself is **GPL-3.0-or-later** — see the root [`LICENSE`](../LICENSE).

This note lists redistribution-relevant third-party pieces that ship in, or are
required to build, the **full** Android Shell APK (`dev.tunebag.shell`). It is
not an exhaustive inventory of every transitive crate or pub package.

## Full Android APK

| Component | Role | License (upstream) | How Tunebag obtains it |
|-----------|------|--------------------|------------------------|
| [youtubedl-android](https://github.com/yausername/youtubedl-android) (`io.github.junkfood02.youtubedl-android:library`) | Bionic Python + QuickJS natives (`libpython.so`, `libpython.zip.so`, `libqjs.so`) for residual origin fetch | GPLv3 | Gradle `fullImplementation` — see [`apps/shell/android/app/build.gradle`](../apps/shell/android/app/build.gradle) |
| [yt-dlp](https://github.com/yt-dlp/yt-dlp) zipapp | Origin download script staged into full flavor assets | Unlicense | [`scripts/bundle_ytdlp_android.sh`](../scripts/bundle_ytdlp_android.sh) (pinned release + SHA-256) |
| [flutter_zxing](https://pub.dev/packages/flutter_zxing) | Pairing QR camera scan (Shell) | MIT | Flutter dependency |
| [zxing-cpp](https://github.com/zxing-cpp/zxing-cpp) | Barcode engine used by flutter_zxing | Apache-2.0 | Built via flutter_zxing |
| Flutter SDK / engine | Shell UI host | BSD-style (Flutter) | Flutter toolchain — see Flutter’s own LICENSE |
| `tunebag-core` (Rust) + crates.io deps | Device core NDK `libtunebag_core.so` | GPL-3.0-or-later (this repo); deps mostly MIT/Apache-2.0 | [`scripts/build_tunebag_core_android.sh`](../scripts/build_tunebag_core_android.sh) |

The **restricted** flavor (`dev.tunebag.shell.store`) omits youtubedl-android and the yt-dlp asset; pairing QR still uses flutter_zxing.

## Desktop notes

Desktop full SKUs expect **ffmpeg** and **yt-dlp** on `PATH` (or env overrides) rather than bundling the Android AAR Python stack. Licenses for those tools are the upstream projects’.

## See also

- F-Droid build notes: [`docs/f-droid.md`](f-droid.md)
- Android packaging: [`apps/shell/android/README.md`](../apps/shell/android/README.md)
