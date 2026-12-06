#!/usr/bin/env bash
# Build release APK for Tunebag Shell Android SKU flavor (full or restricted).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SHELL_DIR="${ROOT}/apps/shell"
DIST="${DIST:-$ROOT/dist}"
FLAVOR="${FLAVOR:-full}"

if ! command -v flutter >/dev/null 2>&1; then
  echo "flutter not in PATH — install Flutter SDK and re-run." >&2
  exit 1
fi

echo "Staging embedded Python for Android…"
"${ROOT}/scripts/bundle_python_android.sh"
STAGING="${STAGING:-$ROOT/dist/python-android-staging}"
export TUNEBAG_PYTHON_ANDROID_STAGING="${STAGING}"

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