#!/usr/bin/env bash
# Build release APK for Tunebag Shell Android SKU flavor (full or restricted).
# Device core host is tunebag-core (Rust) via NDK arm64-v8a (shell-dogfood 07).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SHELL_DIR="${ROOT}/apps/shell"
DIST="${DIST:-$ROOT/dist}"
FLAVOR="${FLAVOR:-full}"

if ! command -v flutter >/dev/null 2>&1; then
  echo "flutter not in PATH — install Flutter SDK and re-run." >&2
  exit 1
fi

echo "Building libtunebag_core.so (Android arm64-v8a, release)…"
CORE_SO="$(RELEASE=1 "${ROOT}/scripts/build_tunebag_core_android.sh" | tail -1)"
if [[ ! -f "${CORE_SO}" ]]; then
  echo "libtunebag_core.so missing after NDK build: ${CORE_SO}" >&2
  exit 1
fi
echo "Staged ${CORE_SO}"

# Full SKU needs yt-dlp in flavor assets for YouTube/SoundCloud residual origin.
# Restricted never ships it (origin_fetch off). Hard-fail so full releases never silently lack the binary.
if [[ "${FLAVOR}" == "full" ]]; then
  echo "Bundling yt-dlp into full flavor assets…"
  "${ROOT}/scripts/bundle_ytdlp_android.sh"
fi

pushd "${SHELL_DIR}" >/dev/null
flutter pub get
if [[ ! -f android/app/build.gradle ]] && [[ ! -f android/app/build.gradle.kts ]]; then
  echo "Generating Android platform tree (first-time)…"
  flutter create --platforms=android --project-name tunebag_shell .
  echo "Re-merge android/ overrides from git (Manifest, flavors) — see android/README.md."
fi
flutter build apk --release --flavor "${FLAVOR}"
popd >/dev/null

APK="$(find "${SHELL_DIR}/build/app/outputs/flutter-apk" -name "app-${FLAVOR}-release.apk" -o -name "app-release.apk" 2>/dev/null | head -1)"
if [[ -z "${APK}" || ! -f "${APK}" ]]; then
  echo "Release APK not found under apps/shell/build/app/outputs/flutter-apk" >&2
  exit 1
fi

mkdir -p "${DIST}"
OUT="${DIST}/tunebag-shell-android-${FLAVOR}.apk"
cp "${APK}" "${OUT}"
echo "APK: ${OUT}"
