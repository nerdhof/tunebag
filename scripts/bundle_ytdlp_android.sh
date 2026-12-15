#!/usr/bin/env bash
# Stage the yt-dlp *script* (data, not glibc standalone) into full flavor assets.
# Bionic Python comes from Gradle fullImplementation youtubedl-android (libpython*.so).
#
# Usage (from repo root):
#   ./scripts/bundle_ytdlp_android.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST_DIR="${ROOT}/apps/shell/android/app/src/full/assets"
DEST="${DEST_DIR}/yt-dlp"
VERSION="${YTDLP_ANDROID_LIB_VERSION:-0.18.1}"
AAR="$(find "${HOME}/.gradle/caches/modules-2/files-2.1/io.github.junkfood02.youtubedl-android/library/${VERSION}" \
  -name 'library-*.aar' 2>/dev/null | head -1 || true)"

mkdir -p "${DEST_DIR}"

if [[ -z "${AAR}" || ! -f "${AAR}" ]]; then
  echo "youtubedl-android ${VERSION} AAR not in Gradle cache — resolving…" >&2
  # Trigger a one-shot dependency resolve via the Shell Android project if present.
  if [[ -f "${ROOT}/apps/shell/android/gradlew" ]]; then
    (cd "${ROOT}/apps/shell/android" && ./gradlew :app:dependencies --configuration fullReleaseRuntimeClasspath >/dev/null)
  fi
  AAR="$(find "${HOME}/.gradle/caches/modules-2/files-2.1/io.github.junkfood02.youtubedl-android/library/${VERSION}" \
    -name 'library-*.aar' 2>/dev/null | head -1 || true)"
fi

if [[ -z "${AAR}" || ! -f "${AAR}" ]]; then
  echo "error: library-${VERSION}.aar not found; build the full APK once or install the Maven artifact." >&2
  exit 1
fi

TMP="$(mktemp -d)"
trap 'rm -rf "${TMP}"' EXIT
unzip -qo "${AAR}" "res/raw/ytdlp" -d "${TMP}"
cp "${TMP}/res/raw/ytdlp" "${DEST}.tmp"
mv "${DEST}.tmp" "${DEST}"
echo "${DEST}"
echo "Staged yt-dlp script from ${AAR} (Python runtime ships via jniLibs)." >&2
