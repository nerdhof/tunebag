#!/usr/bin/env bash
# Rebuild shell brand icons from src/tunebag/static/favicon.svg.
# macOS: rounded rect with transparent corners (Dock squircle). Opaque full-bleed
# squares show as sharp tiles on modern macOS.
# Android: legacy mipmaps + API 26+ adaptive icon (avoids tiny glyph in a white pad).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SVG="$ROOT/src/tunebag/static/favicon.svg"
FG_SVG="$ROOT/src/tunebag/static/app-icon-foreground.svg"
MAC_OVERRIDE="$ROOT/apps/shell/macos/overrides/Runner/Assets.xcassets/AppIcon.appiconset"
MAC_RUNNER="$ROOT/apps/shell/macos/Runner/Assets.xcassets/AppIcon.appiconset"
ANDROID_RES="$ROOT/apps/shell/android/app/src/main/res"

if [[ ! -f "$SVG" ]]; then
  echo "missing $SVG" >&2
  exit 1
fi
if [[ ! -f "$FG_SVG" ]]; then
  echo "missing $FG_SVG" >&2
  exit 1
fi
if ! command -v rsvg-convert >/dev/null; then
  echo "rsvg-convert required (brew install librsvg)" >&2
  exit 1
fi

render() {
  local size="$1" out="$2" src="${3:-$SVG}"
  rsvg-convert -w "$size" -h "$size" "$src" -o "$out"
}

echo "macOS AppIcon.appiconset → $MAC_OVERRIDE"
mkdir -p "$MAC_OVERRIDE"
for size in 16 32 64 128 256 512 1024; do
  render "$size" "$MAC_OVERRIDE/app_icon_${size}.png"
done
if [[ -d "$MAC_RUNNER" ]]; then
  for size in 16 32 64 128 256 512 1024; do
    cp -f "$MAC_OVERRIDE/app_icon_${size}.png" "$MAC_RUNNER/app_icon_${size}.png"
  done
  echo "synced → $MAC_RUNNER"
fi
"$ROOT/scripts/generate_macos_appicon_icns.sh"

echo "Android legacy mipmaps + adaptive layers → $ANDROID_RES"
# Launcher legacy sizes (48dp @ mdpi …)
while read -r dir size; do
  mkdir -p "$ANDROID_RES/$dir"
  render "$size" "$ANDROID_RES/$dir/ic_launcher.png"
done <<'EOF'
mipmap-mdpi 48
mipmap-hdpi 72
mipmap-xhdpi 96
mipmap-xxhdpi 144
mipmap-xxxhdpi 192
EOF

# Adaptive foreground is 108dp; mark lives in the center 72dp safe zone
# (see app-icon-foreground.svg). Full-bleed favicon gets clipped by round masks.
while read -r dir size; do
  mkdir -p "$ANDROID_RES/$dir"
  render "$size" "$ANDROID_RES/$dir/ic_launcher_foreground.png" "$FG_SVG"
done <<'EOF'
drawable-mdpi 108
drawable-hdpi 162
drawable-xhdpi 216
drawable-xxhdpi 324
drawable-xxxhdpi 432
EOF

# Fallback drawable used by some tooling / older copies.
mkdir -p "$ANDROID_RES/drawable"
render 192 "$ANDROID_RES/drawable/ic_launcher.png"

mkdir -p "$ANDROID_RES/values"
cat >"$ANDROID_RES/values/colors.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="ic_launcher_background">#0F1115</color>
</resources>
EOF

mkdir -p "$ANDROID_RES/mipmap-anydpi-v26"
cat >"$ANDROID_RES/mipmap-anydpi-v26/ic_launcher.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@color/ic_launcher_background" />
    <foreground android:drawable="@drawable/ic_launcher_foreground" />
</adaptive-icon>
EOF

ROOT="$ROOT" python3 - <<'PY'
from pathlib import Path
import os
from PIL import Image
root = Path(os.environ["ROOT"])
mac = root / "apps/shell/macos/overrides/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_1024.png"
im = Image.open(mac)
corner = im.getpixel((0, 0))
assert corner[3] == 0, f"macOS icon corner must be transparent, got {corner}"
android_fg = root / "apps/shell/android/app/src/main/res/drawable-xxxhdpi/ic_launcher_foreground.png"
im_fg = Image.open(android_fg)
# Safe-zone edge samples (18/108 of canvas) should stay mostly empty of glyph.
w, h = im_fg.size
inset = int(round(w * 18 / 108))
edge = im_fg.getpixel((inset // 2, h // 2))
assert edge[3] == 0, f"adaptive foreground should pad safe-zone margin, got {edge}"
adaptive = root / "apps/shell/android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml"
assert adaptive.is_file()
print(f"ok: macOS corner alpha={corner[3]}; android adaptive safe-zone pad present")
PY

echo "done"
