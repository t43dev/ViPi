#!/bin/bash
# Speech models for voice typing (tinyasr, Apache-2.0; Silero VAD, MIT) at one pinned revision, SHA-256 checked.
# 93 MB unpacked, so not in git.
#   scripts/speech-models.sh [dir]    default build/speech (Rust core: VIPI_SPEECH_MODELS, cargo test --features speech)
set -euo pipefail
cd "$(dirname "$0")/.."
DIR=${1:-build/speech}
REVISION=0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239
mkdir -p "$DIR"
sum() { { shasum -a 256 "$1" 2>/dev/null || sha256sum "$1" 2>/dev/null; } | cut -d' ' -f1; }
while read -r name want; do
  [ "$(sum "$DIR/$name")" = "$want" ] && continue
  echo "fetching $name"
  curl -fsSL --retry 3 "https://huggingface.co/TelegramMessenger/TinyASR/resolve/$REVISION/models/$name.gz" | gunzip > "$DIR/$name.part"
  [ "$(sum "$DIR/$name.part")" = "$want" ] || { echo "checksum mismatch: $name" >&2; rm -f "$DIR/$name.part"; exit 1; }
  mv "$DIR/$name.part" "$DIR/$name"
done <<'LIST'
vi.tzf 6c4f2ad58ad6444bae8c636c98d0ed6ef8305f266bac5769d948dcb366ade31f
zh.tzf 77e634e6b16298862169df056b9f279dc9d4fd13f982eccc4f690c86a35e1bdd
silero_vad.onnx f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31
LIST
