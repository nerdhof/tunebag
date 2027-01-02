#!/usr/bin/env bash
# Build libtunebag_core.a for iOS device + simulator (staticlib + bundled sqlite).
# Emits archive paths on stdout (one per target). Used by bundle_tunebag_core_ios.sh.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "iOS tunebag-core builds require macOS + Xcode." >&2
  exit 1
fi

if [[ -f "${HOME}/.cargo/env" ]]; then
  # shellcheck source=/dev/null
  source "${HOME}/.cargo/env"
fi

if ! command -v cargo >/dev/null 2>&1; then
  echo "cargo not in PATH" >&2
  exit 1
fi

if ! command -v xcrun >/dev/null 2>&1; then
  echo "xcrun not found — install Xcode command-line tools." >&2
  exit 1
fi

CARGO_PROFILE_DIR=debug
RELEASE_FLAG=()
if [[ "${RELEASE:-}" == "1" ]]; then
  CARGO_PROFILE_DIR=release
  RELEASE_FLAG=(--release)
fi

# Device + Apple Silicon simulator. macos-latest runners are arm64.
TARGETS=(aarch64-apple-ios aarch64-apple-ios-sim)

if command -v rustup >/dev/null 2>&1; then
  for t in "${TARGETS[@]}"; do
    rustup target add "${t}" >/dev/null
  done
fi

build_one() {
  local target="$1"
  local sdk
  case "${target}" in
    aarch64-apple-ios) sdk=iphoneos ;;
    aarch64-apple-ios-sim) sdk=iphonesimulator ;;
    *)
      echo "unsupported iOS target: ${target}" >&2
      exit 1
      ;;
  esac

  local sdkroot
  sdkroot="$(xcrun --sdk "${sdk}" --show-sdk-path)"
  export SDKROOT="${sdkroot}"

  echo "Building tunebag-core staticlib for ${target} (${CARGO_PROFILE_DIR}; bundled sqlite)…" >&2
  # Cargo.toml includes crate-type staticlib (alongside cdylib) for xcframework linking.
  if [[ ${#RELEASE_FLAG[@]} -gt 0 ]]; then
    cargo build -p tunebag-core "${RELEASE_FLAG[@]}" --target "${target}" --features bundled-sqlite
  else
    cargo build -p tunebag-core --target "${target}" --features bundled-sqlite
  fi

  local built="${ROOT}/target/${target}/${CARGO_PROFILE_DIR}/libtunebag_core.a"
  if [[ ! -f "${built}" ]]; then
    echo "expected static library missing: ${built}" >&2
    exit 1
  fi
  echo "${built}"
}

for t in "${TARGETS[@]}"; do
  build_one "${t}"
done
