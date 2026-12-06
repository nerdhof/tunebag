#!/usr/bin/env bash
# Build libtunebag_core for the current host (debug unless RELEASE=1).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
PROFILE=dev
if [[ "${RELEASE:-}" == "1" ]]; then
  PROFILE=release
fi
cargo build -p tunebag-core "--${PROFILE}"
LIB_NAME="libtunebag_core"
case "$(uname -s)" in
  Darwin) LIB_NAME="${LIB_NAME}.dylib" ;;
  Linux) LIB_NAME="${LIB_NAME}.so" ;;
  MINGW*|MSYS*|CYGWIN*) LIB_NAME="${LIB_NAME}.dll" ;;
  *) echo "unsupported OS" >&2; exit 1 ;;
esac
echo "${ROOT}/target/${PROFILE}/${LIB_NAME}"