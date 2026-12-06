#!/usr/bin/env bash
# Build release IPA for Tunebag Shell iOS SKU (Full or Restricted / store).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SHELL_DIR="${ROOT}/apps/shell"
DIST="${DIST:-$ROOT/dist}"
SCHEME="${SCHEME:-Restricted}"
FLAVOR="${FLAVOR:-$SCHEME}"

if ! command -v flutter >/dev/null 2>&1; then
  echo "flutter not in PATH — install Flutter SDK and re-run." >&2
  exit 1
fi

if ! command -v pod >/dev/null 2>&1; then
  echo "CocoaPods (pod) not in PATH — required for iOS builds." >&2
  exit 1
fi

echo "Staging tunebag-core for iOS (xcframework when available)…"
"${ROOT}/scripts/bundle_tunebag_core_ios.sh" || true

pushd "${SHELL_DIR}" >/dev/null
flutter pub get
if [[ ! -d ios/Runner.xcodeproj ]] && [[ ! -d ios/Runner.xcworkspace ]]; then
  echo "Generating iOS platform tree (first-time)…"
  flutter create --platforms=ios --project-name tunebag_shell .
  echo "Merge ios/overrides and ios/Config per ios/README.md before App Store builds."
fi

pushd ios >/dev/null
pod install
popd >/dev/null

flutter build ipa --release
popd >/dev/null

IPA="$(find "${SHELL_DIR}/build/ios/ipa" -name "*.ipa" 2>/dev/null | head -1)"
if [[ -z "${IPA}" || ! -f "${IPA}" ]]; then
  echo "Release IPA not found under apps/shell/build/ios/ipa" >&2
  exit 1
fi

mkdir -p "${DIST}"
slug="$(echo "${FLAVOR}" | tr '[:upper:]' '[:lower:]')"
OUT="${DIST}/tunebag-shell-ios-${slug}.ipa"
cp "${IPA}" "${OUT}"
echo "IPA: ${OUT}"