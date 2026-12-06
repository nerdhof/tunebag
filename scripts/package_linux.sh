#!/usr/bin/env bash
# Build release Linux bundle and merge embedded Python (AppDir-style tarball for smoke).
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
"${ROOT}/scripts/bundle_python_linux.sh"
STAGING="${STAGING:-$ROOT/dist/python-linux-staging}"

pushd "${SHELL_DIR}" >/dev/null
flutter pub get
if [[ ! -f linux/CMakeLists.txt ]]; then
  echo "Generating Linux platform tree (first-time)…"
  flutter create --platforms=linux --project-name tunebag_shell .
  echo "Merge linux/overrides into linux/ (see linux/README.md)."
fi
flutter build linux --release
popd >/dev/null

BUILD_DIR="${SHELL_DIR}/build/linux/x64/release/bundle"
if [[ ! -d "${BUILD_DIR}" ]]; then
  BUILD_DIR="$(find "${SHELL_DIR}/build/linux" -path '*/release/bundle' -type d 2>/dev/null | head -1)"
fi
if [[ -z "${BUILD_DIR}" || ! -d "${BUILD_DIR}" ]]; then
  echo "Release bundle not found under apps/shell/build/linux" >&2
  exit 1
fi

PYTHON_DEST="${BUILD_DIR}/data/tunebag/python"
echo "Merging embedded Python into ${PYTHON_DEST}"
rm -rf "${PYTHON_DEST}"
mkdir -p "$(dirname "${PYTHON_DEST}")"
cp -a "${STAGING}/python" "${PYTHON_DEST}"

OUT_DIR="${DIST}/linux-stage"
rm -rf "${OUT_DIR}"
mkdir -p "${OUT_DIR}"
cp -a "${BUILD_DIR}/." "${OUT_DIR}/"

ARCHIVE="${DIST}/${APP_NAME}-${VERSION}-linux-x64.tar.gz"
mkdir -p "${DIST}"
tar -czf "${ARCHIVE}" -C "${OUT_DIR}" .

echo "Linux bundle ready: ${ARCHIVE}"
echo "Run from extracted tree with PYTHONHOME=\$PWD/data/tunebag/python (see linux/README.md)."