#!/usr/bin/env bash
# Stage Windows embeddable CPython 3.12 + tunebag for tunebag_shell.exe.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STAGING="${STAGING:-$ROOT/dist/python-windows-staging}"
PYTHON_VERSION="${PYTHON_VERSION:-3.12}"
EMBED_ZIP="${EMBED_ZIP:-}"
HOST_PYTHON="${HOST_PYTHON:-}"

PYTHON_ROOT="${STAGING}/python"
SITE_DEST="${PYTHON_ROOT}/Lib/site-packages"

extract_embed_zip() {
  local zip_path="$1"
  rm -rf "${PYTHON_ROOT}"
  mkdir -p "${PYTHON_ROOT}"
  echo "Extracting embeddable CPython → ${PYTHON_ROOT}"
  unzip -q -o "${zip_path}" -d "${PYTHON_ROOT}"
  local pth_file="${PYTHON_ROOT}/python${PYTHON_VERSION//./}._pth"
  if [[ -f "${pth_file}" ]]; then
    if ! grep -q '^import site$' "${pth_file}"; then
      echo "import site" >>"${pth_file}"
    fi
    if ! grep -q 'Lib\\site-packages' "${pth_file}"; then
      echo "Lib\\site-packages" >>"${pth_file}"
    fi
  fi
}

if [[ -n "${EMBED_ZIP}" && -f "${EMBED_ZIP}" ]]; then
  extract_embed_zip "${EMBED_ZIP}"
elif [[ -n "${HOST_PYTHON}" && -x "${HOST_PYTHON}" ]]; then
  rm -rf "${PYTHON_ROOT}"
  mkdir -p "${SITE_DEST}" "${PYTHON_ROOT}"
  echo "Using HOST_PYTHON=${HOST_PYTHON} (set EMBED_ZIP for relocatable bundles)."
  cp "${HOST_PYTHON}" "${PYTHON_ROOT}/python.exe"
elif command -v py >/dev/null 2>&1; then
  HOST_PYTHON="$(py -${PYTHON_VERSION} -c 'import sys; print(sys.executable)' 2>/dev/null || true)"
  if [[ -n "${HOST_PYTHON}" ]]; then
    rm -rf "${PYTHON_ROOT}"
    mkdir -p "${SITE_DEST}"
    echo "Using py launcher python: ${HOST_PYTHON}"
  else
    echo "Install embeddable CPython zip (set EMBED_ZIP) or py -${PYTHON_VERSION}." >&2
    exit 1
  fi
else
  cat >&2 <<EOF
Provide a Windows embeddable CPython zip via EMBED_ZIP, or run under Windows with HOST_PYTHON / py.
Example: EMBED_ZIP=dist/python-${PYTHON_VERSION}-embed-amd64.zip $0
EOF
  exit 1
fi

if [[ -z "${HOST_PYTHON:-}" ]]; then
  if [[ -x "${PYTHON_ROOT}/python.exe" ]]; then
    HOST_PYTHON="${PYTHON_ROOT}/python.exe"
  fi
fi

if [[ -z "${HOST_PYTHON:-}" || ! -x "${HOST_PYTHON}" ]]; then
  echo "No python.exe available to pip install tunebag." >&2
  exit 1
fi

mkdir -p "${SITE_DEST}"
echo "Installing tunebag into ${SITE_DEST}"
# Install from CWD as ".[dev]" so Git Bash does not mangle "${ROOT}[dev]" into an invalid req.
"${HOST_PYTHON}" -m pip install --upgrade pip >/dev/null
(
  cd "${ROOT}"
  "${HOST_PYTHON}" -m pip install --target "${SITE_DEST}" ".[dev]"
)

cat >"${STAGING}/README.txt" <<EOF
Tunebag Windows embedded Python layout (ticket 11).

Copy into release bundle:
  python/  → next to tunebag_shell.exe (data\\python)

Set at launch (windows/overrides):
  PYTHONHOME=%INSTALL%\\data\\python
  PYTHONPATH=%INSTALL%\\data\\python\\Lib\\site-packages

User data: %USERPROFILE%\\.tunebag\\<device_name>\\ (ADR-0013)

Built from: ${ROOT}
EOF

echo "Staging complete: ${STAGING}"