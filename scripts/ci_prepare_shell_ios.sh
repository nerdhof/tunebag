#!/usr/bin/env bash
# Prepare the gitignored iOS Runner tree for packaging / CI:
# flutter create (if needed) → merge ios/overrides/Runner keys → wire Restricted/Full xcconfig.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SHELL_DIR="${ROOT}/apps/shell"
IOS_DIR="${SHELL_DIR}/ios"
OVERRIDES="${IOS_DIR}/overrides/Runner"
CONFIG_SRC="${IOS_DIR}/Config"
SCHEME="${SCHEME:-Restricted}"

# CocoaPods needs a UTF-8 locale.
export LANG="${LANG:-en_US.UTF-8}"
export LC_ALL="${LC_ALL:-en_US.UTF-8}"

if ! command -v flutter >/dev/null 2>&1; then
  echo "flutter not in PATH — install Flutter SDK and re-run." >&2
  exit 1
fi

if [[ ! -d "${OVERRIDES}" ]]; then
  echo "missing overrides: ${OVERRIDES}" >&2
  exit 1
fi

case "${SCHEME}" in
  Restricted|restricted) SKU_CONFIG="Restricted.xcconfig" ;;
  Full|full) SKU_CONFIG="Full.xcconfig" ;;
  *)
    echo "SCHEME must be Restricted or Full (got: ${SCHEME})" >&2
    exit 1
    ;;
esac

pushd "${SHELL_DIR}" >/dev/null
flutter pub get
if [[ ! -d ios/Runner.xcodeproj ]]; then
  echo "Generating iOS platform tree…"
  flutter create --platforms=ios --project-name tunebag_shell .
fi
popd >/dev/null

PLIST="${IOS_DIR}/Runner/Info.plist"
if [[ ! -f "${PLIST}" ]]; then
  echo "Runner Info.plist missing after flutter create: ${PLIST}" >&2
  exit 1
fi

echo "Merging ios/overrides/Runner keys into Runner/Info.plist…"
python3 - "${OVERRIDES}/Info.plist" "${PLIST}" <<'PY'
"""Merge override Info.plist keys into the Flutter-generated Runner Info.plist."""
from __future__ import annotations

import plistlib
import sys
from pathlib import Path

override_path = Path(sys.argv[1])
target_path = Path(sys.argv[2])
override = plistlib.loads(override_path.read_bytes())
target = plistlib.loads(target_path.read_bytes())
for key, value in override.items():
    target[key] = value
target_path.write_bytes(plistlib.dumps(target))
print(f"Merged {len(override)} override key(s) into {target_path}")
PY

echo "Wiring SKU xcconfig (${SKU_CONFIG}) into Flutter/Release.xcconfig…"
if [[ ! -f "${CONFIG_SRC}/${SKU_CONFIG}" ]]; then
  echo "missing SKU xcconfig: ${CONFIG_SRC}/${SKU_CONFIG}" >&2
  exit 1
fi

RELEASE_XCCONFIG="${IOS_DIR}/Flutter/Release.xcconfig"
DEBUG_XCCONFIG="${IOS_DIR}/Flutter/Debug.xcconfig"
INCLUDE_LINE="#include? \"../Config/${SKU_CONFIG}\""

for xc in "${RELEASE_XCCONFIG}" "${DEBUG_XCCONFIG}"; do
  if [[ ! -f "${xc}" ]]; then
    echo "missing ${xc}" >&2
    exit 1
  fi
  # Drop any previous Tunebag SKU include, then append the selected one.
  python3 - "${xc}" "${INCLUDE_LINE}" <<'PY'
from pathlib import Path
import sys
path = Path(sys.argv[1])
include = sys.argv[2]
lines = [ln for ln in path.read_text().splitlines() if "Config/Restricted.xcconfig" not in ln and "Config/Full.xcconfig" not in ln]
if include not in lines:
    lines.append(include)
path.write_text("\n".join(lines) + "\n")
print(f"Updated {path} → {include}")
PY
done

# Uncomment Podfile platform so CocoaPods does not guess.
PODFILE="${IOS_DIR}/Podfile"
if [[ -f "${PODFILE}" ]]; then
  python3 - "${PODFILE}" <<'PY'
from pathlib import Path
import re
import sys
path = Path(sys.argv[1])
text = path.read_text()
orig = text
# Prefer an explicit iOS 13+ platform (matches plugin podspec).
text2, n = re.subn(
    r"^#\s*platform\s*:\s*ios\s*,\s*'[^']+'\s*$",
    "platform :ios, '13.0'",
    text,
    count=1,
    flags=re.M,
)
if n == 0 and "platform :ios" not in text:
    text2 = "platform :ios, '13.0'\n" + text
if text2 != orig:
    path.write_text(text2)
    print(f"Set platform :ios, '13.0' in {path}")
else:
    print(f"Podfile platform already set in {path}")
PY
fi

echo "iOS Shell Runner ready for packaging (SCHEME=${SCHEME})."
