#!/usr/bin/env bash
# Build libtunebag_core for the current host (debug unless RELEASE=1).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
PROFILE=dev
if [[ "${RELEASE:-}" == "1" ]]; then
  PROFILE=release
fi

USE_BUNDLED_SQLITE=0
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*) USE_BUNDLED_SQLITE=1 ;;
esac
if [[ "${BUNDLED_SQLITE:-}" == "1" ]]; then
  USE_BUNDLED_SQLITE=1
fi

if [[ "${USE_BUNDLED_SQLITE}" == "1" ]]; then
  echo "Building tunebag-core (${PROFILE}; bundled sqlite)…"
  cargo build -p tunebag-core "--${PROFILE}" --features bundled-sqlite
else
  cargo build -p tunebag-core "--${PROFILE}"
fi

OUT_DIR="${ROOT}/target/${PROFILE}"
case "$(uname -s)" in
  Darwin)
    echo "${OUT_DIR}/libtunebag_core.dylib"
    ;;
  Linux)
    echo "${OUT_DIR}/libtunebag_core.so"
    ;;
  MINGW*|MSYS*|CYGWIN*)
    # MSVC/gnu: cdylib is tunebag_core.dll (no lib prefix). Accept either.
    if [[ -f "${OUT_DIR}/tunebag_core.dll" ]]; then
      echo "${OUT_DIR}/tunebag_core.dll"
    elif [[ -f "${OUT_DIR}/libtunebag_core.dll" ]]; then
      echo "${OUT_DIR}/libtunebag_core.dll"
    else
      echo "tunebag_core.dll missing under ${OUT_DIR}" >&2
      exit 1
    fi
    ;;
  *) echo "unsupported OS" >&2; exit 1 ;;
esac
