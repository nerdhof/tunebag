#!/usr/bin/env bash
# Build release Linux bundle with Rust Device core (Python escape hatch still bundled).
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

echo "Preparing Linux Runner tree…"
"${ROOT}/scripts/ci_prepare_shell_linux.sh"

echo "Staging embedded Python (TUNEBAG_CORE_BACKEND=python escape hatch)…"
"${ROOT}/scripts/bundle_python_linux.sh"
STAGING="${STAGING:-$ROOT/dist/python-linux-staging}"

echo "Building libtunebag_core (release, bundled sqlite)…"
CORE_BUILT="$(RELEASE=1 BUNDLED_SQLITE=1 "${ROOT}/scripts/build_tunebag_core.sh" | tail -1)"
CORE_STAGE="${DIST}/tunebag-core-linux"
rm -rf "${CORE_STAGE}"
mkdir -p "${CORE_STAGE}"
cp "${CORE_BUILT}" "${CORE_STAGE}/libtunebag_core.so"
export TUNEBAG_CORE_LIB="${CORE_STAGE}/libtunebag_core.so"

pushd "${SHELL_DIR}" >/dev/null
flutter pub get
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

echo "Bundling libtunebag_core into ${BUILD_DIR}"
cp "${CORE_STAGE}/libtunebag_core.so" "${BUILD_DIR}/lib/libtunebag_core.so"
# Also next to the binary for $ORIGIN fallback.
cp "${CORE_STAGE}/libtunebag_core.so" "${BUILD_DIR}/libtunebag_core.so"
[[ -f "${BUILD_DIR}/lib/libtunebag_core.so" ]] \
  || { echo "libtunebag_core.so missing from bundle" >&2; exit 1; }

# Packaged = no silent Python fallback.
mkdir -p "${BUILD_DIR}/data/tunebag"
echo "1" > "${BUILD_DIR}/data/tunebag/require_rust_core"
# Wrapper env for require-rust (plugin reads TUNEBAG_REQUIRE_RUST_CORE).
cat > "${BUILD_DIR}/tunebag-run.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
export TUNEBAG_REQUIRE_RUST_CORE=1
# Prefer bundled lib next to binary / in lib/
export LD_LIBRARY_PATH="${HERE}:${HERE}/lib:${LD_LIBRARY_PATH:-}"
# Escape hatch still needs PYTHONHOME when TUNEBAG_CORE_BACKEND=python.
if [[ -d "${HERE}/data/tunebag/python" ]]; then
  export PYTHONHOME="${HERE}/data/tunebag/python"
  export PYTHONPATH="${PYTHONHOME}/lib/python3.12/site-packages:${PYTHONHOME}/lib/python3.12${PYTHONPATH:+:$PYTHONPATH}"
fi
exec "${HERE}/tunebag_shell" "$@"
EOF
chmod +x "${BUILD_DIR}/tunebag-run.sh"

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
echo "Run: extract, then ./tunebag-run.sh (sets TUNEBAG_REQUIRE_RUST_CORE + LD_LIBRARY_PATH)."
