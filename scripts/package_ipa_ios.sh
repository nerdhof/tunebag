#!/usr/bin/env bash
# Build release IPA for Tunebag Shell iOS SKU (Restricted dogfood default; Full optional).
# Requires TunebagCore.xcframework (bundle_tunebag_core_ios.sh) and Apple signing for device IPA.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SHELL_DIR="${ROOT}/apps/shell"
DIST="${DIST:-$ROOT/dist}"
SCHEME="${SCHEME:-Restricted}"
FLAVOR="${FLAVOR:-$SCHEME}"
EXPORT_OPTIONS="${EXPORT_OPTIONS:-${ROOT}/apps/shell/ios/ExportOptions-development.plist}"
XCFRAMEWORK="${ROOT}/apps/shell/macos/TunebagDeviceCore/ios/Frameworks/TunebagCore.xcframework"

# CocoaPods needs a UTF-8 locale (otherwise Encoding::CompatibilityError on install).
export LANG="${LANG:-en_US.UTF-8}"
export LC_ALL="${LC_ALL:-en_US.UTF-8}"


if ! command -v flutter >/dev/null 2>&1; then
  echo "flutter not in PATH — install Flutter SDK and re-run." >&2
  exit 1
fi

if ! command -v pod >/dev/null 2>&1; then
  echo "CocoaPods (pod) not in PATH — required for iOS builds." >&2
  exit 1
fi

case "${SCHEME}" in
  Restricted|restricted|Full|full) ;;
  *)
    echo "SCHEME must be Restricted or Full (got: ${SCHEME})" >&2
    exit 1
    ;;
esac

echo "Building tunebag-core iOS xcframework…"
RELEASE="${RELEASE:-1}" "${ROOT}/scripts/bundle_tunebag_core_ios.sh"
if [[ ! -d "${XCFRAMEWORK}" ]]; then
  echo "TunebagCore.xcframework missing after bundle: ${XCFRAMEWORK}" >&2
  exit 1
fi

SCHEME="${SCHEME}" "${ROOT}/scripts/ci_prepare_shell_ios.sh"

pushd "${SHELL_DIR}" >/dev/null
flutter pub get
pushd ios >/dev/null
pod install
popd >/dev/null

BUILD_ARGS=(build ipa --release)
if [[ -n "${VERSION:-}" ]]; then
  BUILD_ARGS+=(--build-name="${VERSION}" --build-number="$(echo "${VERSION}" | tr -cd '0-9' | tail -c 8)")
fi

# Export options + team from env when provided (CI manual signing).
if [[ -n "${APPLE_TEAM_ID:-}" ]]; then
  EXPORT_TMP="$(mktemp -t tunebag-export.XXXXXX.plist)"
  python3 - "${EXPORT_OPTIONS}" "${EXPORT_TMP}" "${APPLE_TEAM_ID}" <<'PY'
import os
import plistlib
import sys
from pathlib import Path
src, dst, team = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
data = plistlib.loads(src.read_bytes())
data["teamID"] = team
data["signingStyle"] = "manual"
scheme = os.environ.get("SCHEME", "Restricted")
bundle = "dev.tunebag.shell.store" if scheme.lower().startswith("restricted") else "dev.tunebag.shell"
profile_name = os.environ.get("APPLE_PROVISIONING_PROFILE_NAME", "").strip()
if profile_name:
    data["provisioningProfiles"] = {bundle: profile_name}
dst.write_bytes(plistlib.dumps(data))
PY
  EXPORT_OPTIONS="${EXPORT_TMP}"
  trap 'rm -f "${EXPORT_TMP}"' EXIT
fi

if [[ ! -f "${EXPORT_OPTIONS}" ]]; then
  echo "ExportOptions plist missing: ${EXPORT_OPTIONS}" >&2
  exit 1
fi

BUILD_ARGS+=(--export-options-plist="${EXPORT_OPTIONS}")

echo "flutter ${BUILD_ARGS[*]}"
flutter "${BUILD_ARGS[@]}"
popd >/dev/null

IPA="$(find "${SHELL_DIR}/build/ios/ipa" -name "*.ipa" 2>/dev/null | head -1)"
if [[ -z "${IPA}" || ! -f "${IPA}" ]]; then
  echo "Release IPA not found under apps/shell/build/ios/ipa" >&2
  exit 1
fi

mkdir -p "${DIST}"
slug="$(echo "${FLAVOR}" | tr '[:upper:]' '[:lower:]')"
if [[ -n "${VERSION:-}" ]]; then
  OUT="${DIST}/tunebag-shell-ios-${slug}-${VERSION}.ipa"
else
  OUT="${DIST}/tunebag-shell-ios-${slug}.ipa"
fi
cp "${IPA}" "${OUT}"
echo "IPA: ${OUT}"
