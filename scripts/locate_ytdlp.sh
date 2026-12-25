#!/usr/bin/env bash
# Locate or stage a yt-dlp binary for Rust origin fetch (YouTube / SoundCloud residual).
# Resolution order matches tunebag-core: TUNEBAG_YTDLP → PATH → Homebrew / ~/.local/bin
# (core also checks a binary adjacent to the running exe).
#
# Usage:
#   ./scripts/locate_ytdlp.sh              # print absolute path or exit 1
#   DEST=path ./scripts/locate_ytdlp.sh     # copy into DEST (file path)
#   STAGE_MACOS_APP=1 ./scripts/locate_ytdlp.sh
#     → copy into dist staging hint: dist/ytdlp/yt-dlp (for DMG packaging hooks)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

resolve() {
  if [[ -n "${TUNEBAG_YTDLP:-}" && -x "${TUNEBAG_YTDLP}" ]]; then
    echo "${TUNEBAG_YTDLP}"
    return 0
  fi
  if command -v yt-dlp >/dev/null 2>&1; then
    command -v yt-dlp
    return 0
  fi
  # Homebrew / pipx common locations
  for candidate in \
    /opt/homebrew/bin/yt-dlp \
    /usr/local/bin/yt-dlp \
    "${HOME}/.local/bin/yt-dlp"; do
    if [[ -x "${candidate}" ]]; then
      echo "${candidate}"
      return 0
    fi
  done
  return 1
}

if ! BIN="$(resolve)"; then
  echo "yt-dlp not found. Install (e.g. brew install yt-dlp) or set TUNEBAG_YTDLP=/path/to/yt-dlp" >&2
  exit 1
fi

if [[ -n "${DEST:-}" ]]; then
  mkdir -p "$(dirname "${DEST}")"
  cp -f "${BIN}" "${DEST}"
  chmod +x "${DEST}"
  echo "${DEST}"
  exit 0
fi

if [[ "${STAGE_MACOS_APP:-}" == "1" ]]; then
  DEST_DIR="${ROOT}/dist/ytdlp"
  mkdir -p "${DEST_DIR}"
  cp -f "${BIN}" "${DEST_DIR}/yt-dlp"
  chmod +x "${DEST_DIR}/yt-dlp"
  echo "${DEST_DIR}/yt-dlp"
  echo "Place or symlink this next to the Shell executable, or set TUNEBAG_YTDLP at launch." >&2
  exit 0
fi

echo "${BIN}"
