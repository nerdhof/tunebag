#!/usr/bin/env bash
# Prepare the gitignored Windows Runner tree for packaging / CI:
# flutter create (if needed) → merge windows/overrides into windows/runner.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SHELL_DIR="${ROOT}/apps/shell"
WIN_DIR="${SHELL_DIR}/windows"
OVERRIDES="${WIN_DIR}/overrides"

if ! command -v flutter >/dev/null 2>&1; then
  echo "flutter not in PATH — install Flutter SDK and re-run." >&2
  exit 1
fi

pushd "${SHELL_DIR}" >/dev/null
flutter pub get
if [[ ! -f windows/CMakeLists.txt ]]; then
  echo "Generating Windows platform tree…"
  flutter create --platforms=windows --project-name tunebag_shell .
fi
popd >/dev/null

if [[ ! -f "${WIN_DIR}/CMakeLists.txt" ]]; then
  echo "windows/CMakeLists.txt missing after flutter create" >&2
  exit 1
fi

# Overrides are optional after Python sunset (no required embed sources).
mkdir -p "${WIN_DIR}/runner"
if [[ -d "${OVERRIDES}" ]]; then
  echo "Merging windows/overrides → windows/runner…"
  shopt -s nullglob
  for f in "${OVERRIDES}"/*; do
    base="$(basename "$f")"
    case "$base" in
      tunebag_python_environment.*) continue ;;
    esac
    cp -a "$f" "${WIN_DIR}/runner/"
  done
else
  echo "No windows/overrides — using stock Flutter create tree."
fi

echo "Windows shell tree ready."
