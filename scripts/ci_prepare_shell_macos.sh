#!/usr/bin/env bash
# Prepare the gitignored macOS Runner tree for packaging / CI:
# flutter create (if needed) → merge macos/overrides/Runner → ensure
# TunebagPythonEnvironment.swift is in the Xcode Sources build phase and the
# AppIcon.icns post-embed copy lands in the assemble shell script.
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
"""Idempotently wire TunebagPythonEnvironment.swift + AppIcon.icns assemble copy."""
from __future__ import annotations

import re
import sys
from pathlib import Path

pbx_path = Path(sys.argv[1])
text = pbx_path.read_text()
orig = text

FILE_REF = "B7E4A91C2F5D48A19C0E3D01"
BUILD_FILE = "B7E4A91C2F5D48A19C0E3D02"

if "TunebagPythonEnvironment.swift" not in text:
    build_line = (
        f"\t\t{BUILD_FILE} /* TunebagPythonEnvironment.swift in Sources */ = "
        f"{{isa = PBXBuildFile; fileRef = {FILE_REF} /* TunebagPythonEnvironment.swift */; }};\n"
    )
    file_line = (
        f"\t\t{FILE_REF} /* TunebagPythonEnvironment.swift */ = "
        '{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; '
        'path = TunebagPythonEnvironment.swift; sourceTree = "<group>"; };\n'
    )
    if "/* Begin PBXBuildFile section */\n" not in text:
        raise SystemExit("PBXBuildFile section missing")
    text = text.replace(
        "/* Begin PBXBuildFile section */\n",
        "/* Begin PBXBuildFile section */\n" + build_line,
        1,
    )
    text = text.replace(
        "/* Begin PBXFileReference section */\n",
        "/* Begin PBXFileReference section */\n" + file_line,
        1,
    )

    # Prefer inserting after AppDelegate.swift in the Runner group.
    group_pat = re.compile(
        r"(33CC10F02044A3C60003C045 /\* AppDelegate\.swift \*/,\n)"
    )
    if group_pat.search(text):
        text = group_pat.sub(
            rf"\1\t\t\t\t{FILE_REF} /* TunebagPythonEnvironment.swift */,\n",
            text,
            count=1,
        )
    else:
        mf = re.compile(r"(MainFlutterWindow\.swift \*/,\n)")
        if not mf.search(text):
            raise SystemExit("could not find Runner group child list to patch")
        text = mf.sub(
            rf"\1\t\t\t\t{FILE_REF} /* TunebagPythonEnvironment.swift */,\n",
            text,
            count=1,
        )

    sources_pat = re.compile(
        r"(33CC10E92044A3C60003C045 /\* Sources \*/ = \{"
        r".*?files = \(\n)",
        re.S,
    )
    m = sources_pat.search(text)
    if not m:
        raise SystemExit("Runner Sources build phase not found")
    text = (
        text[: m.end()]
        + f"\t\t\t\t{BUILD_FILE} /* TunebagPythonEnvironment.swift in Sources */,\n"
        + text[m.end() :]
    )
    print("Added TunebagPythonEnvironment.swift to project.pbxproj")
else:
    print("TunebagPythonEnvironment.swift already referenced in project.pbxproj")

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
    # Fresh flutter create ends the embed line with: macos_assemble.sh embed\n";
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

if [[ ! -f "${MACOS_DIR}/Runner/TunebagPythonEnvironment.swift" ]]; then
  echo "TunebagPythonEnvironment.swift missing under macos/Runner after merge" >&2
  exit 1
fi

echo "macOS Shell Runner ready for packaging."
