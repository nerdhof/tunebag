#!/usr/bin/env bash
# Stage the official yt-dlp *zipapp* (Python script) into full flavor assets.
# Bionic Python + QuickJS still come from Gradle fullImplementation youtubedl-android.
# Do not use the AAR's embedded yt-dlp — it lags releases and breaks YouTube EJS/nsig.
#
# Usage (from repo root):
#   ./scripts/bundle_ytdlp_android.sh
# Optional:
#   YTDLP_BUNDLE_VERSION=2026.12.12 YTDLP_BUNDLE_SHA256=… ./scripts/bundle_ytdlp_android.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST_DIR="${ROOT}/apps/shell/android/app/src/full/assets"
DEST="${DEST_DIR}/yt-dlp"
# Pin to a release that solves current YouTube JS challenges (see laptop smoke 2026-12-15).
VERSION="${YTDLP_BUNDLE_VERSION:-2026.12.12}"
# sha256 of https://github.com/yt-dlp/yt-dlp/releases/download/${VERSION}/yt-dlp
EXPECTED_SHA256="${YTDLP_BUNDLE_SHA256:-64dc23fcd1838b1c085d20b4e60c63add7d8847f93348f58f28dc91ddf9a07cf}"
URL="https://github.com/yt-dlp/yt-dlp/releases/download/${VERSION}/yt-dlp"

mkdir -p "${DEST_DIR}"
TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT
OUT="${TMP}/yt-dlp"

echo "Downloading yt-dlp ${VERSION} zipapp…" >&2
if command -v curl >/dev/null 2>&1; then
  curl -fsSL --retry 3 --retry-delay 2 -o "${OUT}" "${URL}"
elif command -v wget >/dev/null 2>&1; then
  wget -q -O "${OUT}" "${URL}"
else
  echo "error: need curl or wget to fetch ${URL}" >&2
  exit 1
fi

if command -v shasum >/dev/null 2>&1; then
  GOT="$(shasum -a 256 "${OUT}" | awk '{print $1}')"
elif command -v sha256sum >/dev/null 2>&1; then
  GOT="$(sha256sum "${OUT}" | awk '{print $1}')"
else
  echo "error: need shasum or sha256sum to verify download" >&2
  exit 1
fi
if [[ "${GOT}" != "${EXPECTED_SHA256}" ]]; then
  echo "error: yt-dlp ${VERSION} sha256 mismatch" >&2
  echo "  expected: ${EXPECTED_SHA256}" >&2
  echo "  got:      ${GOT}" >&2
  exit 1
fi

# Sanity: zipapp shebang + version string when Python is available.
if ! head -1 "${OUT}" | grep -q 'python'; then
  echo "error: downloaded file does not look like a yt-dlp zipapp" >&2
  exit 1
fi
if command -v python3 >/dev/null 2>&1; then
  GOT_VER="$(python3 "${OUT}" --version 2>/dev/null || true)"
  if [[ -n "${GOT_VER}" && "${GOT_VER}" != "${VERSION}" ]]; then
    echo "warning: yt-dlp --version is '${GOT_VER}', expected '${VERSION}'" >&2
  fi
fi

cp "${OUT}" "${DEST}.tmp"
mv "${DEST}.tmp" "${DEST}"
chmod 644 "${DEST}"
echo "${DEST}"
echo "Staged yt-dlp ${VERSION} zipapp (Python/QuickJS still from youtubedl-android jniLibs)." >&2
