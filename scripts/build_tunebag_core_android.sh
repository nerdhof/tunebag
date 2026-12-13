#!/usr/bin/env bash
# Build libtunebag_core.so for Android arm64-v8a (NDK) and stage it into the
# TunebagDeviceCore plugin jniLibs tree for APK packaging (shell-dogfood 07).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# Prefer rustup toolchain (Android std); fall back to PATH cargo.
if [[ -f "${HOME}/.cargo/env" ]]; then
  # shellcheck source=/dev/null
  source "${HOME}/.cargo/env"
fi

TARGET=aarch64-linux-android
API="${ANDROID_API:-24}"
CARGO_PROFILE_DIR=debug
RELEASE_FLAG=()
if [[ "${RELEASE:-}" == "1" ]]; then
  CARGO_PROFILE_DIR=release
  RELEASE_FLAG=(--release)
fi

NDK_ROOT="${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}"
if [[ -z "${NDK_ROOT}" ]]; then
  SDK_ROOT="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-${HOME}/Library/Android/sdk}}"
  if [[ -d "${SDK_ROOT}/ndk" ]]; then
    # Newest installed NDK (numeric-ish directory names).
    NDK_ROOT="$(ls -1d "${SDK_ROOT}/ndk"/* 2>/dev/null | sort -V | tail -1 || true)"
  fi
fi
if [[ -z "${NDK_ROOT}" || ! -d "${NDK_ROOT}" ]]; then
  echo "Android NDK not found. Set ANDROID_NDK_HOME or install under \$ANDROID_HOME/ndk." >&2
  exit 1
fi

HOST_TAG="$(uname -s | tr '[:upper:]' '[:lower:]')"
case "$(uname -m)" in
  arm64|aarch64) HOST_ARCH=arm64 ;;
  x86_64) HOST_ARCH=x86_64 ;;
  *) HOST_ARCH="$(uname -m)" ;;
esac
# NDK prebuilt folders are darwin-x86_64 even on Apple Silicon (Rosetta / universal).
PREBUILT=""
for candidate in \
  "${NDK_ROOT}/toolchains/llvm/prebuilt/${HOST_TAG}-x86_64" \
  "${NDK_ROOT}/toolchains/llvm/prebuilt/${HOST_TAG}-${HOST_ARCH}" \
  "${NDK_ROOT}/toolchains/llvm/prebuilt/"*; do
  if [[ -d "${candidate}" ]]; then
    PREBUILT="${candidate}"
    break
  fi
done
if [[ -z "${PREBUILT}" ]]; then
  echo "NDK LLVM prebuilt toolchain not found under ${NDK_ROOT}" >&2
  exit 1
fi

CLANG="${PREBUILT}/bin/${TARGET}${API}-clang"
AR="${PREBUILT}/bin/llvm-ar"
if [[ ! -x "${CLANG}" ]]; then
  echo "NDK clang missing: ${CLANG}" >&2
  exit 1
fi

# Ensure Android rust-std is present when rustup is available.
if command -v rustup >/dev/null 2>&1; then
  rustup target add "${TARGET}" >/dev/null
fi

export AR_aarch64_linux_android="${AR}"
export CC_aarch64_linux_android="${CLANG}"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="${CLANG}"
# ring / bundled sqlite need the NDK clang as c++ host for build scripts occasionally.
export ANDROID_NDK_HOME="${NDK_ROOT}"
export ANDROID_NDK_ROOT="${NDK_ROOT}"

echo "Building tunebag-core for ${TARGET} (API ${API}, ${CARGO_PROFILE_DIR}; bundled sqlite)…"
# bundled-sqlite is also implied by target cfg; pass the feature for clarity / contract tests.
if [[ ${#RELEASE_FLAG[@]} -gt 0 ]]; then
  cargo build -p tunebag-core "${RELEASE_FLAG[@]}" --target "${TARGET}" --features bundled-sqlite
else
  cargo build -p tunebag-core --target "${TARGET}" --features bundled-sqlite
fi

BUILT="${ROOT}/target/${TARGET}/${CARGO_PROFILE_DIR}/libtunebag_core.so"
if [[ ! -f "${BUILT}" ]]; then
  echo "expected shared library missing: ${BUILT}" >&2
  exit 1
fi

STAGE="${ROOT}/apps/shell/macos/TunebagDeviceCore/android/src/main/jniLibs/arm64-v8a"
mkdir -p "${STAGE}"
cp "${BUILT}" "${STAGE}/libtunebag_core.so"
echo "${STAGE}/libtunebag_core.so"
