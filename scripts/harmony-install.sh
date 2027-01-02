#!/usr/bin/env bash
# Sign the HarmonyOS keyboard with the debug certificate and install it on a phone over USB or Wi-Fi debugging.
#   scripts/harmony-install.sh udid      print the connected phone's UDID (to register it in AppGallery Connect)
#   scripts/harmony-install.sh [hap]     sign (default: the HAP from harmony-release.sh) and install, then switch to ViPi
# Settings in .env are those of harmony-release.sh (harmony/README.md), plus:
#   HARMONY_DEBUG_CERT      debug certificate (.cer) issued by AppGallery Connect for the key pair
#   HARMONY_DEBUG_PROFILE   debug profile (.p7b) for bundle dev.t43.vipi with the phone's UDID
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
set -a; . "$here/.env"; [ -z "${HARMONY_SIGNING_ENV:-}" ] || . "$HARMONY_SIGNING_ENV"; set +a
: "${HARMONY_TOOLS:?set HARMONY_TOOLS to the command-line-tools folder}"
hdc="$HARMONY_TOOLS/sdk/default/openharmony/toolchains/hdc"
if [ "${1:-}" = udid ]; then
  "$hdc" list targets
  "$hdc" shell bm get --udid
  exit 0
fi
: "${HARMONY_SIGN_TOOLS:?set HARMONY_SIGN_TOOLS to a folder with hap-sign-tool.jar}"
: "${HARMONY_DEBUG_CERT:?}" "${HARMONY_DEBUG_PROFILE:?}"
release="${HARMONY_RELEASE_DIR:-/var/tmp/vipi-harmony-release}"
in="${1:-$release/src/harmony/entry/build/default/outputs/default/entry-default-unsigned.hap}"
out="$release/dist/entry-debug-signed.hap"
java -jar "$HARMONY_SIGN_TOOLS/hap-sign-tool.jar" sign-app -mode localSign -signAlg SHA256withECDSA \
  -keyAlias "$HARMONY_KEY_ALIAS" -keyPwd "$HARMONY_KEYSTORE_PASSWORD" \
  -keystoreFile "$HARMONY_KEYSTORE" -keystorePwd "$HARMONY_KEYSTORE_PASSWORD" \
  -appCertFile "$HARMONY_DEBUG_CERT" -profileFile "$HARMONY_DEBUG_PROFILE" -inFile "$in" -outFile "$out" -signCode 1
"$hdc" install -r "$out"
"$hdc" shell ime -e dev.t43.vipi || true
"$hdc" shell ime -s dev.t43.vipi || true
"$hdc" shell ime -g || true
