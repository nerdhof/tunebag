#!/usr/bin/env bash
# Build TunebagCore.xcframework (static + FFI header) for iOS Shell linking.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="${DIST:-$ROOT/dist}"
OUT="${OUT:-$DIST/tunebag-core-ios}"
HEADERS="${OUT}/headers"
XCFRAMEWORK="${OUT}/TunebagCore.xcframework"
PLUGIN_FRAMEWORKS="${ROOT}/apps/shell/macos/TunebagDeviceCore/ios/Frameworks"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "bundle_tunebag_core_ios.sh requires macOS + Xcode." >&2
  exit 1
fi

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "xcodebuild not found — install Xcode." >&2
  exit 1
fi

mkdir -p "${OUT}" "${HEADERS}"
# Header only (no modulemap): Swift uses TunebagCoreEmbed.h in the plugin pod; the
# xcframework supplies the static archives for linking.
cp "${ROOT}/crates/tunebag-core/include/tunebag_core.h" "${HEADERS}/tunebag_core.h"

# Collect device + sim .a paths from the build script (stdout only).
# Bash 3.2 (macOS /bin/bash) has no mapfile — accumulate via while-read.
DEVICE_A=""
SIM_A=""
while IFS= read -r a; do
  [[ -z "${a}" ]] && continue
  case "${a}" in
    */aarch64-apple-ios/*) DEVICE_A="${a}" ;;
    */aarch64-apple-ios-sim/*) SIM_A="${a}" ;;
  esac
done < <("${ROOT}/scripts/build_tunebag_core_ios.sh")

if [[ -z "${DEVICE_A}" || -z "${SIM_A}" ]]; then
  echo "could not classify archives (device=${DEVICE_A:-missing} sim=${SIM_A:-missing})" >&2
  exit 1
fi

rm -rf "${XCFRAMEWORK}"
echo "Creating ${XCFRAMEWORK}…"
xcodebuild -create-xcframework \
  -library "${DEVICE_A}" -headers "${HEADERS}" \
  -library "${SIM_A}" -headers "${HEADERS}" \
  -output "${XCFRAMEWORK}"

mkdir -p "${PLUGIN_FRAMEWORKS}"
rm -rf "${PLUGIN_FRAMEWORKS}/TunebagCore.xcframework"
cp -R "${XCFRAMEWORK}" "${PLUGIN_FRAMEWORKS}/TunebagCore.xcframework"

echo "${XCFRAMEWORK}"
