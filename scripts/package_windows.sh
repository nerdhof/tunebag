#!/usr/bin/env bash
# Build release Windows folder and merge embedded Python (zip installer smoke).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SHELL_DIR="${ROOT}/apps/shell"
VERSION="${VERSION:-0.1.0}"
DIST="${DIST:-$ROOT/dist}"
APP_NAME="${APP_NAME:-Tunebag}"

if ! command -v flutter >/dev/null 2>&1; then
  echo "flutter not in PATH — install Flutter SDK and re-run." >&2
  exit 1
fi

echo "Staging embedded Python…"
"${ROOT}/scripts/bundle_python_windows.sh"
STAGING="${STAGING:-$ROOT/dist/python-windows-staging}"

pushd "${SHELL_DIR}" >/dev/null
flutter pub get
if [[ ! -f windows/CMakeLists.txt ]]; then
  echo "Generating Windows platform tree (first-time)…"
  flutter create --platforms=windows --project-name tunebag_shell .
  echo "Merge windows/overrides into windows/ (see windows/README.md)."
fi
flutter build windows --release
popd >/dev/null

BUILD_DIR="${SHELL_DIR}/build/windows/x64/runner/Release"
if [[ ! -d "${BUILD_DIR}" ]]; then
  BUILD_DIR="$(find "${SHELL_DIR}/build/windows" -path '*/Release' -type d 2>/dev/null | head -1)"
fi
if [[ -z "${BUILD_DIR}" || ! -d "${BUILD_DIR}" ]]; then
  echo "Release folder not found under apps/shell/build/windows" >&2
  exit 1
fi

PYTHON_DEST="${BUILD_DIR}/data/python"
echo "Merging embedded Python into ${PYTHON_DEST}"
rm -rf "${PYTHON_DEST}"
mkdir -p "${PYTHON_DEST}"
cp -a "${STAGING}/python/." "${PYTHON_DEST}/"

OUT_DIR="${DIST}/windows-stage"
rm -rf "${OUT_DIR}"
mkdir -p "${OUT_DIR}"
cp -a "${BUILD_DIR}/." "${OUT_DIR}/"

ARCHIVE="${DIST}/${APP_NAME}-${VERSION}-windows-x64.zip"
mkdir -p "${DIST}"
rm -f "${ARCHIVE}"
if command -v zip >/dev/null 2>&1; then
  (cd "${OUT_DIR}" && zip -qr "${ARCHIVE}" .)
else
  ARCHIVE="${DIST}/${APP_NAME}-${VERSION}-windows-x64"
  cp -a "${OUT_DIR}" "${ARCHIVE}"
  echo "zip not found — staged folder: ${ARCHIVE}"
  exit 0
fi

echo "Windows bundle ready: ${ARCHIVE}"
echo "Data dir: %USERPROFILE%\\.tunebag\\<name>\\ (see windows/README.md)."