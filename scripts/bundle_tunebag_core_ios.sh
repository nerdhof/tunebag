#!/usr/bin/env bash
# Prepare tunebag-core for iOS linking (xcframework / staticlib) — ticket 12 extension.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="${DIST:-$ROOT/dist}"
OUT="${OUT:-$DIST/tunebag-core-ios}"

echo "tunebag-core iOS artifact: not built in this repo slice yet."
echo "Expected output (future): \${OUT}/TunebagCore.xcframework"
echo "See crates/tunebag-core/README.md and scripts/build_tunebag_core.sh (macOS/Linux only today)."

mkdir -p "${OUT}"
cat >"${OUT}/README.txt" <<'EOF'
iOS Device core host requires tunebag-core as an xcframework (static + FFI).
build_tunebag_core.sh does not emit iOS targets yet; StubHostBridge.swift fails start until linked.
EOF

echo "Wrote ${OUT}/README.txt (blocker documented)."
exit 0