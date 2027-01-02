#!/usr/bin/env bash
# Import Apple development/ad-hoc certificate + provisioning profile for CI IPA export.
# Required env (fail loud if missing):
#   APPLE_CERTIFICATE_BASE64
#   APPLE_CERTIFICATE_PASSWORD
#   APPLE_PROVISIONING_PROFILE_BASE64
#   APPLE_TEAM_ID
# Optional:
#   APPLE_PROVISIONING_PROFILE_NAME  (ExportOptions provisioningProfiles value)
#   KEYCHAIN_PASSWORD                (default: tunebag-ci)
#
# When GITHUB_ENV is set, appends APPLE_TEAM_ID and APPLE_PROVISIONING_PROFILE_NAME for later steps.
set -euo pipefail

need() {
  local name="$1"
  if [[ -z "${!name:-}" ]]; then
    echo "missing required secret/env: ${name}" >&2
    echo "iOS dogfood IPA needs Apple development/ad-hoc signing; refusing unsigned fake release." >&2
    exit 1
  fi
}

need APPLE_CERTIFICATE_BASE64
need APPLE_CERTIFICATE_PASSWORD
need APPLE_PROVISIONING_PROFILE_BASE64
need APPLE_TEAM_ID

KEYCHAIN_PASSWORD="${KEYCHAIN_PASSWORD:-tunebag-ci}"
KEYCHAIN_PATH="${RUNNER_TEMP:-/tmp}/tunebag-ios-signing.keychain-db"
CERT_PATH="${RUNNER_TEMP:-/tmp}/tunebag-ios-cert.p12"
PROFILE_PATH="${RUNNER_TEMP:-/tmp}/tunebag-ios.mobileprovision"

echo "Importing Apple signing materials into temporary keychain…"
security create-keychain -p "${KEYCHAIN_PASSWORD}" "${KEYCHAIN_PATH}"
security set-keychain-settings -lut 21600 "${KEYCHAIN_PATH}"
security unlock-keychain -p "${KEYCHAIN_PASSWORD}" "${KEYCHAIN_PATH}"

echo "${APPLE_CERTIFICATE_BASE64}" | base64 --decode >"${CERT_PATH}"
security import "${CERT_PATH}" -P "${APPLE_CERTIFICATE_PASSWORD}" -A -t cert -f pkcs12 \
  -k "${KEYCHAIN_PATH}"
# shellcheck disable=SC2046
security list-keychain -d user -s "${KEYCHAIN_PATH}" $(security list-keychain -d user | sed -e s/\"//g)
security set-key-partition-list -S apple-tool:,apple: -s -k "${KEYCHAIN_PASSWORD}" "${KEYCHAIN_PATH}"

echo "${APPLE_PROVISIONING_PROFILE_BASE64}" | base64 --decode >"${PROFILE_PATH}"
PROFILE_PLIST="$(security cms -D -i "${PROFILE_PATH}")"
PROFILE_UUID="$(/usr/libexec/PlistBuddy -c 'Print UUID' /dev/stdin <<<"${PROFILE_PLIST}")"
PROFILE_NAME="$(/usr/libexec/PlistBuddy -c 'Print Name' /dev/stdin <<<"${PROFILE_PLIST}")"
mkdir -p "${HOME}/Library/MobileDevice/Provisioning Profiles"
cp "${PROFILE_PATH}" "${HOME}/Library/MobileDevice/Provisioning Profiles/${PROFILE_UUID}.mobileprovision"

export APPLE_TEAM_ID
export APPLE_PROVISIONING_PROFILE_NAME="${APPLE_PROVISIONING_PROFILE_NAME:-${PROFILE_NAME}}"
echo "Apple signing ready (team=${APPLE_TEAM_ID}, profile=${APPLE_PROVISIONING_PROFILE_NAME})."

if [[ -n "${GITHUB_ENV:-}" ]]; then
  {
    echo "APPLE_TEAM_ID=${APPLE_TEAM_ID}"
    echo "APPLE_PROVISIONING_PROFILE_NAME=${APPLE_PROVISIONING_PROFILE_NAME}"
  } >>"${GITHUB_ENV}"
fi
