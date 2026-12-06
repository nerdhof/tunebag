#!/usr/bin/env bash
# Stage tunebag + deps for Chaquopy / APK embedding (ticket 07).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STAGING="${STAGING:-$ROOT/dist/python-android-staging}"
PYTHON_VERSION="${PYTHON_VERSION:-3.12}"
HOST_PYTHON="${HOST_PYTHON:-python${PYTHON_VERSION}}"

if ! command -v "${HOST_PYTHON}" >/dev/null 2>&1; then
  if command -v "python3" >/dev/null 2>&1; then
    HOST_PYTHON="python3"
  else
    echo "Set HOST_PYTHON to a Python ${PYTHON_VERSION}+ interpreter." >&2
    exit 1
  fi
fi

SITE_DEST="${STAGING}/site-packages"
REQUIREMENTS="${STAGING}/requirements-wheel-tree.txt"

rm -rf "${STAGING}"
mkdir -p "${SITE_DEST}"

echo "Installing tunebag into ${SITE_DEST} (per-ABI wheels may be re-staged in Gradle)"
"${HOST_PYTHON}" -m pip install --upgrade pip >/dev/null
"${HOST_PYTHON}" -m pip install \
  --target "${SITE_DEST}" \
  "${ROOT}[dev]"

"${HOST_PYTHON}" -m pip freeze --path "${SITE_DEST}" >"${REQUIREMENTS}"

cat >"${STAGING}/README.txt" <<EOF
Tunebag Android embedded Python layout (ticket 07).

Copy site-packages into Chaquopy pip block or APK assets per apps/shell/android/README.md.

Default ABI focus: arm64-v8a (sideload full SKU).

Built from: ${ROOT}
EOF

echo "Staging complete: ${STAGING}"