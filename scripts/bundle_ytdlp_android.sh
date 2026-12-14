#!/usr/bin/env bash
# Stage an aarch64 Linux yt-dlp binary into the Android **full** flavor assets.
# Restricted flavor has no assets copy — origin stays off.
#
# Usage (from repo root):
#   ./scripts/bundle_ytdlp_android.sh
# Optional: YTDLP_URL=... to override the download URL.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST_DIR="${ROOT}/apps/shell/android/app/src/full/assets"
DEST="${DEST_DIR}/yt-dlp"
# Official yt-dlp standalone builds: linux aarch64.
URL="${YTDLP_URL:-https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_linux_aarch64}"

mkdir -p "${DEST_DIR}"
echo "Downloading ${URL} → ${DEST}" >&2
curl -fsSL -o "${DEST}.tmp" "${URL}"
chmod +x "${DEST}.tmp"
mv "${DEST}.tmp" "${DEST}"
echo "${DEST}"
echo "Full APK packaging will include this asset; Kotlin extracts it and sets TUNEBAG_YTDLP on start." >&2
