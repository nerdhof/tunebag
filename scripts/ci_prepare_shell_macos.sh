#!/usr/bin/env bash
# Prepare the gitignored macOS Runner tree for packaging / CI:
# flutter create (if needed) → merge macos/overrides/Runner → ensure
# the AppIcon.icns post-embed copy lands in the assemble shell script.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SHELL_DIR="${ROOT}/apps/shell"
MACOS_DIR="${SHELL_DIR}/macos"
OVERRIDES="${MACOS_DIR}/overrides/Runner"
PBXPROJ="${MACOS_DIR}/Runner.xcodeproj/project.pbxproj"

if ! command -v flutter >/dev/null 2>&1; then
  echo "flutter not in PATH — install Flutter SDK and re-run." >&2
  exit 1
fi

if [[ ! -d "${OVERRIDES}" ]]; then
  echo "missing overrides: ${OVERRIDES}" >&2
  exit 1
fi

pushd "${SHELL_DIR}" >/dev/null
flutter pub get
if [[ ! -d macos/Runner.xcodeproj ]]; then
  echo "Generating macOS platform tree…"
  flutter create --platforms=macos --project-name tunebag_shell .
fi
popd >/dev/null

if [[ ! -f "${PBXPROJ}" ]]; then
  echo "Runner.xcodeproj missing after flutter create: ${PBXPROJ}" >&2
  exit 1
fi

echo "Merging macos/overrides/Runner → macos/Runner…"
mkdir -p "${MACOS_DIR}/Runner"
cp -a "${OVERRIDES}/." "${MACOS_DIR}/Runner/"

python3 - "${PBXPROJ}" <<'PY'
"""Idempotently wire AppIcon.icns assemble copy."""
from __future__ import annotations

import sys
from pathlib import Path

pbx_path = Path(sys.argv[1])
text = pbx_path.read_text()
orig = text

ICNS_MARKER = "Runner/Resources/AppIcon.icns"
if ICNS_MARKER not in text:
    snippet = (
        "\\n# actool writes a truncated AppIcon.icns (16/128 only). "
        "Control Center Now Playing"
        "\\n# uses that file for the source-app badge and can keep a stale Flutter logo."
        f'\\nICNS=\\"${{SRCROOT}}/{ICNS_MARKER}\\"'
        '\\nDEST=\\"${BUILT_PRODUCTS_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}/AppIcon.icns\\"'
        '\\nif [ -f \\"$ICNS\\" ]; then cp -f \\"$ICNS\\" \\"$DEST\\"; fi\\n'
    )
    embed = 'macos_assemble.sh embed\\n"'
    if embed not in text:
        print(
            "warning: could not patch AppIcon.icns copy into assemble phase "
            "(asset catalog icon still applies)",
            file=sys.stderr,
        )
    else:
        text = text.replace(embed, f"macos_assemble.sh embed{snippet}\"", 1)
        print("Patched macos_assemble embed phase to copy AppIcon.icns")
else:
    print("AppIcon.icns assemble copy already present in project.pbxproj")

if text != orig:
    pbx_path.write_text(text)
PY

echo "macOS Shell Runner ready for packaging."
