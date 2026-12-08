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
REQUIREMENTS_CHAQUO="${STAGING}/requirements-chaquopy.txt"

rm -rf "${STAGING}"
mkdir -p "${SITE_DEST}"

echo "Installing tunebag (runtime only, no [dev]) into ${SITE_DEST}"
"${HOST_PYTHON}" -m pip install --upgrade pip >/dev/null
"${HOST_PYTHON}" -m pip install \
  --target "${SITE_DEST}" \
  "${ROOT}"

"${HOST_PYTHON}" -m pip freeze --path "${SITE_DEST}" >"${REQUIREMENTS}"

# Chaquopy pip -r: local package path (must contain a slash) + frozen deps without tunebag.
{
  echo "${ROOT}/."
  grep -viE '^(tunebag==|tunebag[[:space:]]*@)' "${REQUIREMENTS}" || true
} >"${REQUIREMENTS_CHAQUO}"

cat >"${STAGING}/README.txt" <<EOF
Tunebag Android embedded Python layout (shell-dogfood 06 / native-client 07).

Runtime package only (no pytest/ruff). Chaquopy in apps/shell/android installs via
requirements-chaquopy.txt (repo path + frozen deps).

Default ABI focus: arm64-v8a (sideload full SKU).

Built from: ${ROOT}
EOF

echo "Staging complete: ${STAGING}"