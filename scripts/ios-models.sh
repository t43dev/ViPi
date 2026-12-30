#!/bin/bash
# Models in the iOS keyboard's bundle, not in git: word suggestions (scripts/suggest-models.sh, ios/Suggest/) and voice
# typing (scripts/speech-models.sh, ios/Speech/). ios-build.sh, ios-type.sh, ios-demo.sh and ios-testflight.sh call it.
# A Mac that builds from a fresh tree each time keeps a copy in ~/vipi-suggest-cache (VIPI_MODEL_CACHE).
#   scripts/ios-models.sh
set -euo pipefail
cd "$(dirname "$0")/.."
CACHE=${VIPI_MODEL_CACHE:-}
mkdir -p ios/Suggest ios/Speech
if [ -n "$CACHE" ]; then
  mkdir -p "$CACHE"
  cp -n "$CACHE"/*.bin ios/Suggest/ 2>/dev/null || true
  cp -n "$CACHE"/*.tzf "$CACHE"/*.onnx ios/Speech/ 2>/dev/null || true
fi
scripts/suggest-models.sh ios/Suggest
scripts/speech-models.sh ios/Speech
if [ -n "$CACHE" ]; then cp -n ios/Suggest/*.bin ios/Speech/*.tzf ios/Speech/*.onnx "$CACHE"/ 2>/dev/null || true; fi
