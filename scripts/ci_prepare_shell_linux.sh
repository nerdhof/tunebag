#!/usr/bin/env bash
# Prepare the gitignored Linux Runner tree for packaging / CI:
# flutter create (if needed) → merge linux/overrides into linux/runner.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SHELL_DIR="${ROOT}/apps/shell"
LINUX_DIR="${SHELL_DIR}/linux"
OVERRIDES="${LINUX_DIR}/overrides"

if ! command -v flutter >/dev/null 2>&1; then
  echo "flutter not in PATH — install Flutter SDK and re-run." >&2
  exit 1
fi

pushd "${SHELL_DIR}" >/dev/null
flutter pub get
if [[ ! -f linux/CMakeLists.txt ]]; then
  echo "Generating Linux platform tree…"
  flutter create --platforms=linux --project-name tunebag_shell .
fi
popd >/dev/null

if [[ ! -f "${LINUX_DIR}/CMakeLists.txt" ]]; then
  echo "linux/CMakeLists.txt missing after flutter create" >&2
  exit 1
fi

# Flutter 3.16+ places app sources under linux/runner/; older trees used linux/.
# Overrides are optional after Python sunset (no required embed sources).
RUNNER_DIR="${LINUX_DIR}/runner"
if [[ ! -d "${RUNNER_DIR}" ]]; then
  RUNNER_DIR="${LINUX_DIR}"
fi

if [[ -d "${OVERRIDES}" ]]; then
  echo "Merging linux/overrides → ${RUNNER_DIR#$SHELL_DIR/}…"
  if [[ -f "${OVERRIDES}/my_application.cc" ]]; then
    cp -a "${OVERRIDES}/my_application.cc" "${RUNNER_DIR}/"
  fi
else
  echo "No linux/overrides — using stock Flutter create tree."
fi

echo "Linux shell tree ready."
