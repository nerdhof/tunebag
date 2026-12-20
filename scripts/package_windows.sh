#!/usr/bin/env bash
# Build release Windows folder with Rust Device core (Python escape hatch still bundled).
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

echo "Preparing Windows Runner tree…"
"${ROOT}/scripts/ci_prepare_shell_windows.sh"

echo "Staging embedded Python (TUNEBAG_CORE_BACKEND=python escape hatch)…"
"${ROOT}/scripts/bundle_python_windows.sh"
STAGING="${STAGING:-$ROOT/dist/python-windows-staging}"

echo "Building libtunebag_core (release, bundled sqlite)…"
CORE_BUILT="$(RELEASE=1 BUNDLED_SQLITE=1 "${ROOT}/scripts/build_tunebag_core.sh" | tail -1)"
# On Windows the cdylib may be tunebag_core.dll (no lib prefix) depending on cargo.
if [[ ! -f "${CORE_BUILT}" ]]; then
  ALT="${ROOT}/target/release/tunebag_core.dll"
  if [[ -f "${ALT}" ]]; then
    CORE_BUILT="${ALT}"
  fi
fi
CORE_STAGE="${DIST}/tunebag-core-windows"
rm -rf "${CORE_STAGE}"
mkdir -p "${CORE_STAGE}"
cp "${CORE_BUILT}" "${CORE_STAGE}/tunebag_core.dll"
# MSVC link needs the import library; GNU can link the DLL. Prefer .dll.lib / .lib for CMake.
CORE_DIR="$(dirname "${CORE_BUILT}")"
IMPORT_LIB=""
for candidate in \
  "${CORE_DIR}/tunebag_core.dll.lib" \
  "${CORE_DIR}/tunebag_core.lib" \
  "${CORE_DIR}/libtunebag_core.dll.a"; do
  if [[ -f "${candidate}" ]]; then
    IMPORT_LIB="${candidate}"
    break
  fi
done
if [[ -n "${IMPORT_LIB}" ]]; then
  cp "${IMPORT_LIB}" "${CORE_STAGE}/$(basename "${IMPORT_LIB}")"
  export TUNEBAG_CORE_LIB="${CORE_STAGE}/$(basename "${IMPORT_LIB}")"
  export TUNEBAG_CORE_DLL="${CORE_STAGE}/tunebag_core.dll"
else
  # Fallback: link the DLL path directly (MinGW-style).
  export TUNEBAG_CORE_LIB="${CORE_STAGE}/tunebag_core.dll"
  export TUNEBAG_CORE_DLL="${CORE_STAGE}/tunebag_core.dll"
fi

pushd "${SHELL_DIR}" >/dev/null
flutter pub get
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

echo "Bundling tunebag_core.dll into ${BUILD_DIR}"
DLL_SRC="${TUNEBAG_CORE_DLL:-${CORE_STAGE}/tunebag_core.dll}"
cp "${DLL_SRC}" "${BUILD_DIR}/tunebag_core.dll"
[[ -f "${BUILD_DIR}/tunebag_core.dll" ]] \
  || { echo "tunebag_core.dll missing from Release folder" >&2; exit 1; }

mkdir -p "${BUILD_DIR}/data/tunebag"
echo "1" > "${BUILD_DIR}/data/tunebag/require_rust_core"

# Sidecar launcher sets require-rust for packaged runs.
cat > "${BUILD_DIR}/tunebag-run.cmd" <<'EOF'
@echo off
setlocal
set TUNEBAG_REQUIRE_RUST_CORE=1
if exist "%~dp0data\python" (
  set "PYTHONHOME=%~dp0data\python"
  set "PYTHONPATH=%PYTHONHOME%\Lib\site-packages;%PYTHONHOME%"
)
"%~dp0tunebag_shell.exe" %*
EOF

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
elif command -v python >/dev/null 2>&1 || command -v python3 >/dev/null 2>&1; then
  # Prefer Python zipfile: Git Bash paths break PowerShell Compress-Archive.
  PY_BIN="$(command -v python3 2>/dev/null || command -v python)"
  "${PY_BIN}" - "${OUT_DIR}" "${ARCHIVE}" <<'PY'
import sys, zipfile
from pathlib import Path
src, dest = Path(sys.argv[1]), Path(sys.argv[2])
with zipfile.ZipFile(dest, "w", compression=zipfile.ZIP_DEFLATED) as zf:
    for path in src.rglob("*"):
        if path.is_file():
            zf.write(path, path.relative_to(src).as_posix())
print(f"wrote {dest}")
PY
elif command -v powershell >/dev/null 2>&1; then
  OUT_WIN="${OUT_DIR}"
  ARCH_WIN="${ARCHIVE}"
  if command -v cygpath >/dev/null 2>&1; then
    OUT_WIN="$(cygpath -w "${OUT_DIR}")"
    ARCH_WIN="$(cygpath -w "${ARCHIVE}")"
  fi
  powershell -NoProfile -Command \
    "Compress-Archive -Path '${OUT_WIN}\\*' -DestinationPath '${ARCH_WIN}' -Force"
else
  ARCHIVE="${DIST}/${APP_NAME}-${VERSION}-windows-x64"
  cp -a "${OUT_DIR}" "${ARCHIVE}"
  echo "zip not found — staged folder: ${ARCHIVE}"
  exit 0
fi

echo "Windows bundle ready: ${ARCHIVE}"
echo "Run tunebag-run.cmd (sets TUNEBAG_REQUIRE_RUST_CORE). Data: %USERPROFILE%\\.tunebag\\<name>\\"
