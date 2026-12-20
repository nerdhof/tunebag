#!/usr/bin/env bash
# Stage CPython 3.12 + tunebag wheel tree for embedding in tunebag_shell (Linux).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STAGING="${STAGING:-$ROOT/dist/python-linux-staging}"
PYTHON_VERSION="${PYTHON_VERSION:-3.12}"
PYTHON_STANDALONE_URL="${PYTHON_STANDALONE_URL:-}"
PYTHON_STANDALONE_ROOT="${PYTHON_STANDALONE_ROOT:-}"

STD_REL="lib/python${PYTHON_VERSION}"
SITE_REL="${STD_REL}/site-packages"
PYTHON_ROOT="${STAGING}/python"

stage_from_standalone_tree() {
  local src="$1"
  if [[ ! -x "${src}/bin/python3" && ! -x "${src}/bin/python${PYTHON_VERSION}" ]]; then
    echo "Standalone tree missing bin/python3 under ${src}" >&2
    exit 1
  fi
  rm -rf "${PYTHON_ROOT}"
  mkdir -p "${PYTHON_ROOT}"
  echo "Copying standalone Python → ${PYTHON_ROOT}"
  cp -a "${src}/." "${PYTHON_ROOT}/"
}

if [[ -n "${PYTHON_STANDALONE_ROOT}" && -d "${PYTHON_STANDALONE_ROOT}" ]]; then
  stage_from_standalone_tree "${PYTHON_STANDALONE_ROOT}"
elif [[ -n "${PYTHON_STANDALONE_URL}" ]]; then
  CACHE="${ROOT}/dist/cpython-standalone-cache"
  mkdir -p "${CACHE}"
  ARCHIVE="${CACHE}/$(basename "${PYTHON_STANDALONE_URL}")"
  if [[ ! -f "${ARCHIVE}" ]]; then
    echo "Downloading ${PYTHON_STANDALONE_URL}"
    curl -fsSL -o "${ARCHIVE}" "${PYTHON_STANDALONE_URL}"
  fi
  EXTRACT="${CACHE}/extracted"
  rm -rf "${EXTRACT}"
  mkdir -p "${EXTRACT}"
  tar -xf "${ARCHIVE}" -C "${EXTRACT}"
  STANDALONE_SRC="$(find "${EXTRACT}" -maxdepth 2 -type d -name 'bin' | head -1 | xargs dirname)"
  stage_from_standalone_tree "${STANDALONE_SRC}"
elif command -v python3.12 >/dev/null 2>&1; then
  HOST_PY="$(command -v python3.12)"
  rm -rf "${PYTHON_ROOT}"
  mkdir -p "${PYTHON_ROOT}/bin" "${PYTHON_ROOT}/${SITE_REL}"
  echo "Using host python3.12 at ${HOST_PY} (set PYTHON_STANDALONE_ROOT for relocatable bundles)."
  ln -sf "${HOST_PY}" "${PYTHON_ROOT}/bin/python3.12"
  ln -sf "${PYTHON_ROOT}/bin/python3.12" "${PYTHON_ROOT}/bin/python3"
  PREFIX="$("${HOST_PY}" -c 'import sys; print(sys.prefix)')"
  if [[ -d "${PREFIX}/${STD_REL}" ]]; then
    mkdir -p "${PYTHON_ROOT}/${STD_REL}"
    cp -a "${PREFIX}/${STD_REL}/." "${PYTHON_ROOT}/${STD_REL}/" || true
  fi
else
  echo "Set PYTHON_STANDALONE_ROOT, PYTHON_STANDALONE_URL, or install python3.12." >&2
  exit 1
fi

PY_BIN="${PYTHON_ROOT}/bin/python${PYTHON_VERSION}"
if [[ ! -x "${PY_BIN}" ]]; then
  PY_BIN="${PYTHON_ROOT}/bin/python3"
fi

echo "Installing tunebag into ${PYTHON_ROOT}/${SITE_REL}"
"${PY_BIN}" -m pip install --upgrade pip >/dev/null
(
  cd "${ROOT}"
  "${PY_BIN}" -m pip install --target "${PYTHON_ROOT}/${SITE_REL}" ".[dev]"
)

cat >"${STAGING}/README.txt" <<EOF
Tunebag Linux embedded Python layout (ticket 11).

Copy into release bundle prefix (e.g. share/tunebag/python next to tunebag_shell binary):
  python/  → entire staged tree

Set at launch (linux/overrides):
  PYTHONHOME=<bundle>/share/tunebag/python
  PYTHONPATH=<bundle>/share/tunebag/python/${SITE_REL}:<bundle>/share/tunebag/python/${STD_REL}

Built from: ${ROOT}
EOF

echo "Staging complete: ${STAGING}"