#!/usr/bin/env bash
# THROWAWAY (deepen-listen 08): convert an Android Device's Cache to seekable Files.
#
# Pulls each File over adb, runs it through the Mac migrator (host ffmpeg), pushes back the
# remuxed ones, then deletes `*.tunebag-seekable` sidecars. Force-stops Shell first.
#
#   scripts/migrate_seekable_android.sh [device_music_dir]
#
# Pick a device with ANDROID_SERIAL when more than one is attached.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ADB="${ADB:-adb}"
DIR="${1:-/sdcard/Android/media/dev.tunebag.shell/music}"
DIR="${DIR%/}"

# Quote for the device shell: `adb shell` re-parses its arguments.
q() {
  local s="$1" escaped="'\\''"
  printf "'%s'" "${s//\'/$escaped}"
}
device() { "$ADB" shell "$@" </dev/null; }

if [[ ! -x "${TUNEBAG_FFMPEG:-}" ]] && ! command -v ffmpeg >/dev/null; then
  echo "ffmpeg not found (install it or set TUNEBAG_FFMPEG)" >&2
  exit 1
fi

(cd "$ROOT" && cargo build -q -p tunebag-core --example migrate_seekable)
MIGRATE="${CARGO_TARGET_DIR:-$ROOT/target}/debug/examples/migrate_seekable"

if ! device "test -d $(q "$DIR")"; then
  echo "no such directory on the device: $DIR" >&2
  exit 1
fi
device "am force-stop dev.tunebag.shell"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

device "find $(q "$DIR") -name .partial -type d -prune -o -type f \
  ! -name '*.tunebag-seekable' ! -name '*.tunebag-remux.tmp.m4a' ! -name .tunebag-push.tmp -print" \
  >"$work/list"

scanned=0
remuxed=0
failed=0

fail() {
  echo "failed $1"
  failed=$((failed + 1))
}

while IFS= read -r file; do
  scanned=$((scanned + 1))
  rm -rf "$work/one"
  mkdir "$work/one"
  if ! "$ADB" pull -q "$file" "$work/one/audio" </dev/null >/dev/null; then
    fail "$file: adb pull failed"
    continue
  fi
  if ! out="$("$MIGRATE" "$work/one" </dev/null 2>"$work/ffmpeg.log")"; then
    tail -n 3 "$work/ffmpeg.log" >&2
    why="$(printf '%s\n' "$out" | sed -n 's/^failed [^:]*: //p')"
    fail "$file: ${why:-migrator failed}"
    continue
  fi
  [[ "$out" == remuxed\ * ]] || continue
  # Push beside the File, then rename over it, so a cut cable cannot truncate it.
  tmp="${file%/*}/.tunebag-push.tmp"
  if "$ADB" push -q "$work/one/audio" "$tmp" </dev/null >/dev/null &&
    device "mv $(q "$tmp") $(q "$file")"; then
    echo "remuxed $file"
    remuxed=$((remuxed + 1))
  else
    device "rm -f $(q "$tmp")" || true
    fail "$file: could not replace the File on the device"
  fi
done <"$work/list"

device "find $(q "$DIR") -type f -name '*.tunebag-seekable' -print -delete" >"$work/sidecars"
sidecars=$(($(wc -l <"$work/sidecars")))

echo "scanned $scanned, remuxed $remuxed, sidecars deleted $sidecars, failed $failed"
[[ $failed -eq 0 ]]
