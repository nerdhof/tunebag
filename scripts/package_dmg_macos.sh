#!/usr/bin/env bash
# Build release .app (via Flutter) and wrap in a drag-install DMG.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SHELL_DIR="${ROOT}/apps/shell"
VERSION="${VERSION:-0.1.0}"
DIST="${DIST:-$ROOT/dist}"
APP_NAME="${APP_NAME:-Tunebag}"
FLUTTER_APP="${FLUTTER_APP:-Tunebag.app}"

if ! command -v flutter >/dev/null 2>&1; then
  echo "flutter not in PATH — install Flutter SDK and re-run." >&2
  exit 1
fi

echo "Staging embedded Python…"
"${ROOT}/scripts/bundle_python_macos.sh"
STAGING="${STAGING:-$ROOT/dist/python-macos-staging}"

# Rust Device core is the packaged default (ADR-0014, ticket 09); the embedded Python above is
# the TUNEBAG_CORE_BACKEND=python escape hatch. Link the dylib into the Runner via the pod
# (TUNEBAG_CORE_LIB) with an @rpath install name, then copy it into Contents/Frameworks below.
echo "Building libtunebag_core (release)…"
CORE_BUILT="$(RELEASE=1 "${ROOT}/scripts/build_tunebag_core.sh" | tail -1)"
CORE_STAGE="${DIST}/tunebag-core-macos"
rm -rf "${CORE_STAGE}"
mkdir -p "${CORE_STAGE}"
cp "${CORE_BUILT}" "${CORE_STAGE}/libtunebag_core.dylib"
install_name_tool -id "@rpath/libtunebag_core.dylib" "${CORE_STAGE}/libtunebag_core.dylib"
codesign --force --sign - "${CORE_STAGE}/libtunebag_core.dylib"
export TUNEBAG_CORE_LIB="${CORE_STAGE}/libtunebag_core.dylib"

pushd "${SHELL_DIR}" >/dev/null
flutter pub get
if [[ ! -d macos/Runner.xcodeproj ]]; then
  echo "Generating macOS platform tree (first-time)…"
  flutter create --platforms=macos --project-name tunebag_shell .
  echo "Merge macos/overrides/Runner into macos/Runner (see macos/README.md)."
fi

# Release Xcode builds are universal by default; Homebrew Python + our Rust
# dylib are host-arch only. Exclude the foreign slice so link does not fail.
# Flutter re-runs pod install during build, so put the exclude in Podfile
# post_install (and Flutter-*.xcconfig for the Runner).
HOST_ARCH="$(uname -m)"
case "${HOST_ARCH}" in
  arm64) FOREIGN_ARCH=x86_64 ;;
  x86_64) FOREIGN_ARCH=arm64 ;;
  *) FOREIGN_ARCH="" ;;
esac
if [[ -n "${FOREIGN_ARCH}" ]]; then
  echo "Constraining macOS Release to ${HOST_ARCH} (exclude ${FOREIGN_ARCH})…"
  mkdir -p macos/Flutter
  for xc in macos/Flutter/Flutter-Release.xcconfig macos/Flutter/Flutter-Debug.xcconfig; do
    [[ -f "${xc}" ]] || continue
    if ! grep -q "EXCLUDED_ARCHS\[sdk=macosx\*\]=${FOREIGN_ARCH}" "${xc}" 2>/dev/null; then
      echo "EXCLUDED_ARCHS[sdk=macosx*]=${FOREIGN_ARCH}" >> "${xc}"
    fi
  done
  if [[ -f macos/Podfile ]] && ! grep -q "TUNEBAG_EXCLUDE_FOREIGN_ARCH" macos/Podfile; then
    # Inject into the existing Flutter post_install (a second post_install would replace it).
    python3 - "${FOREIGN_ARCH}" macos/Podfile <<'PY'
import sys
from pathlib import Path
foreign, path = sys.argv[1], Path(sys.argv[2])
text = path.read_text()
needle = "flutter_additional_macos_build_settings(target)"
if needle not in text:
    raise SystemExit("Podfile missing flutter_additional_macos_build_settings hook")
inject = (
    f"{needle}\n"
    f"      # TUNEBAG_EXCLUDE_FOREIGN_ARCH — host-arch-only Python/Rust\n"
    f"      target.build_configurations.each do |config|\n"
    f"        config.build_settings['EXCLUDED_ARCHS[sdk=macosx*]'] = '{foreign}'\n"
    f"      end"
)
path.write_text(text.replace(needle, inject, 1))
print(f"Podfile post_install excludes {foreign}")
PY
  fi
fi

if [[ -f macos/Podfile ]]; then
  # The podspec reads TUNEBAG_CORE_LIB at install time; refresh so the Runner links the core.
  (cd macos && pod install)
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

echo "Bundling libtunebag_core into ${BUILD_APP}"
cp "${CORE_STAGE}/libtunebag_core.dylib" "${CONTENTS}/Frameworks/libtunebag_core.dylib"
APP_BIN="$(find "${CONTENTS}/MacOS" -type f -perm -u+x | head -1)"
if ! otool -L "${APP_BIN}" | grep -q "@rpath/libtunebag_core.dylib"; then
  echo "Runner does not link libtunebag_core (a packaged app must not run Python by accident). Check TUNEBAG_CORE_LIB and re-run pod install." >&2
  exit 1
fi
[[ -f "${CONTENTS}/Frameworks/libtunebag_core.dylib" ]] || { echo "libtunebag_core.dylib missing from Frameworks" >&2; exit 1; }
# Packaged = no silent Python fallback: an unlinked core must fail at start (DeviceCoreBackendSelection).
/usr/libexec/PlistBuddy -c "Delete :dev.tunebag.require_rust_core" "${CONTENTS}/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :dev.tunebag.require_rust_core bool true" "${CONTENTS}/Info.plist"
[[ "$(/usr/libexec/PlistBuddy -c "Print :dev.tunebag.require_rust_core" "${CONTENTS}/Info.plist")" == "true" ]] \
  || { echo "failed to stamp dev.tunebag.require_rust_core" >&2; exit 1; }
/usr/libexec/PlistBuddy -c "Delete :NSBonjourServices" "${CONTENTS}/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :NSBonjourServices array" "${CONTENTS}/Info.plist"
/usr/libexec/PlistBuddy -c "Add :NSBonjourServices:0 string _tunebag._tcp" "${CONTENTS}/Info.plist"
/usr/libexec/PlistBuddy -c "Delete :NSLocalNetworkUsageDescription" "${CONTENTS}/Info.plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :NSLocalNetworkUsageDescription string Tunebag finds other Devices on your local network to pair and sync your Catalog." "${CONTENTS}/Info.plist"

echo "Merging embedded Python (TUNEBAG_CORE_BACKEND=python escape hatch) into ${BUILD_APP}"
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