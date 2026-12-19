#!/usr/bin/env bash
# Stage CPython 3.12 + tunebag wheel tree for embedding in Tunebag.app.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STAGING="${STAGING:-$ROOT/dist/python-macos-staging}"
PYTHON_VERSION="${PYTHON_VERSION:-3.12}"
BREW_PYTHON="${BREW_PYTHON:-$(brew --prefix "python@${PYTHON_VERSION}" 2>/dev/null || true)}"

if [[ -z "${BREW_PYTHON}" || ! -d "${BREW_PYTHON}" ]]; then
  echo "Install python@${PYTHON_VERSION} (Homebrew) or set BREW_PYTHON." >&2
  exit 1
fi

FRAMEWORK_SRC="${BREW_PYTHON}/Frameworks/Python.framework"
if [[ ! -d "${FRAMEWORK_SRC}" ]]; then
  echo "Missing Python.framework at ${FRAMEWORK_SRC}" >&2
  exit 1
fi

SITE_REL="lib/python${PYTHON_VERSION}/site-packages"
STD_REL="lib/python${PYTHON_VERSION}"
RES_ROOT="${STAGING}/Resources/python"
FRAME_DEST="${STAGING}/Frameworks/Python.framework"
SITE_DEST="${RES_ROOT}/${SITE_REL}"

rm -rf "${STAGING}"
mkdir -p "${STAGING}/Frameworks" "${SITE_DEST}"

echo "Copying Python.framework → ${FRAME_DEST}"
ditto "${FRAMEWORK_SRC}" "${FRAME_DEST}"

echo "Copying stdlib → ${RES_ROOT}/${STD_REL}"
mkdir -p "${RES_ROOT}/${STD_REL}"
ditto "${BREW_PYTHON}/${STD_REL}" "${RES_ROOT}/${STD_REL}" || true

echo "Installing tunebag into ${SITE_DEST}"
# Homebrew CPython is PEP 668 externally-managed; --target still needs the
# break flag (and we avoid upgrading brew's pip into the prefix).
"${BREW_PYTHON}/bin/python${PYTHON_VERSION}" -m pip install \
  --break-system-packages \
  --target "${SITE_DEST}" \
  "${ROOT}[dev]"

cat >"${STAGING}/README.txt" <<EOF
Tunebag macOS embedded Python layout (ticket 06).

Copy into .app bundle:
  Frameworks/Python.framework  → Contents/Frameworks/
  Resources/python/            → Contents/Resources/python/

Set at launch (TunebagDeviceCore / bundle script):
  PYTHONHOME=\$CONTENT/Resources/python
  PYTHONPATH=\$CONTENT/Resources/python/lib/python${PYTHON_VERSION}/site-packages:\$CONTENT/Resources/python/${STD_REL}

Built from: ${ROOT}
EOF

echo "Staging complete: ${STAGING}"