#!/usr/bin/env bash
# Build release .app (via Flutter) and wrap in a drag-install DMG.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SHELL_DIR="${ROOT}/apps/shell"
VERSION="${VERSION:-0.1.0}"
DIST="${DIST:-$ROOT/dist}"
APP_NAME="${APP_NAME:-Tunebag}"
FLUTTER_APP="${FLUTTER_APP:-tunebag_shell.app}"

if ! command -v flutter >/dev/null 2>&1; then
  echo "flutter not in PATH — install Flutter SDK and re-run." >&2
  exit 1
fi

echo "Staging embedded Python…"
"${ROOT}/scripts/bundle_python_macos.sh"
STAGING="${STAGING:-$ROOT/dist/python-macos-staging}"

pushd "${SHELL_DIR}" >/dev/null
flutter pub get
if [[ ! -d macos/Runner.xcodeproj ]]; then
  echo "Generating macOS platform tree (first-time)…"
  flutter create --platforms=macos --project-name tunebag_shell .
  echo "Merge macos/overrides/Runner into macos/Runner (see macos/README.md)."
fi
flutter build macos --release
popd >/dev/null

BUILD_APP="$(find "${SHELL_DIR}/build/macos" -name "${FLUTTER_APP}" -type d | head -1)"
if [[ -z "${BUILD_APP}" || ! -d "${BUILD_APP}" ]]; then
  echo "Release .app not found under apps/shell/build/macos" >&2
  exit 1
fi

CONTENTS="${BUILD_APP}/Contents"
mkdir -p "${CONTENTS}/Frameworks" "${CONTENTS}/Resources"

echo "Merging embedded Python into ${BUILD_APP}"
ditto "${STAGING}/Frameworks/Python.framework" "${CONTENTS}/Frameworks/Python.framework"
ditto "${STAGING}/Resources/python" "${CONTENTS}/Resources/python"

DMG_STAGE="${DIST}/dmg-stage"
rm -rf "${DMG_STAGE}"
mkdir -p "${DMG_STAGE}"
cp -R "${BUILD_APP}" "${DMG_STAGE}/${APP_NAME}.app"
ln -s /Applications "${DMG_STAGE}/Applications"

DMG_PATH="${DIST}/${APP_NAME}-${VERSION}-macos.dmg"
rm -f "${DMG_PATH}"
mkdir -p "${DIST}"
hdiutil create \
  -volname "${APP_NAME}" \
  -srcfolder "${DMG_STAGE}" \
  -ov \
  -format UDZO \
  "${DMG_PATH}"

echo "DMG ready: ${DMG_PATH}"