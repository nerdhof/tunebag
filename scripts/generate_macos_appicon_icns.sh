#!/usr/bin/env bash
# Rebuild apps/shell/macos/.../Resources/AppIcon.icns from the AppIcon.appiconset.
# actool only embeds 16/128 into AppIcon.icns; Control Center Now Playing uses that
# file for the source-app badge, so we ship a complete iconutil icns instead.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/apps/shell/macos/overrides/Runner/Assets.xcassets/AppIcon.appiconset"
OUT_OVERRIDE="$ROOT/apps/shell/macos/overrides/Runner/Resources/AppIcon.icns"
OUT_RUNNER="$ROOT/apps/shell/macos/Runner/Resources/AppIcon.icns"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
ICONSET="$TMP/AppIcon.iconset"
mkdir -p "$ICONSET" "$(dirname "$OUT_OVERRIDE")"
cp "$SRC/app_icon_16.png"   "$ICONSET/icon_16x16.png"
cp "$SRC/app_icon_32.png"   "$ICONSET/icon_16x16@2x.png"
cp "$SRC/app_icon_32.png"   "$ICONSET/icon_32x32.png"
cp "$SRC/app_icon_64.png"   "$ICONSET/icon_32x32@2x.png"
cp "$SRC/app_icon_128.png"  "$ICONSET/icon_128x128.png"
cp "$SRC/app_icon_256.png"  "$ICONSET/icon_128x128@2x.png"
cp "$SRC/app_icon_256.png"  "$ICONSET/icon_256x256.png"
cp "$SRC/app_icon_512.png"  "$ICONSET/icon_256x256@2x.png"
cp "$SRC/app_icon_512.png"  "$ICONSET/icon_512x512.png"
cp "$SRC/app_icon_1024.png" "$ICONSET/icon_512x512@2x.png"
iconutil -c icns "$ICONSET" -o "$OUT_OVERRIDE"
if [[ -d "$(dirname "$OUT_RUNNER")" ]] || mkdir -p "$(dirname "$OUT_RUNNER")"; then
  cp -f "$OUT_OVERRIDE" "$OUT_RUNNER"
fi
echo "Wrote $OUT_OVERRIDE ($(wc -c < "$OUT_OVERRIDE") bytes)"
