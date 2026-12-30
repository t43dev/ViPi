#!/bin/bash
# Lõi Rust cho iOS và macOS (chạy trên Mac có Xcode): thư viện tĩnh đóng thành xcframework, kèm binding Swift sinh
# bằng uniffi. Không lưu trong git; chạy lại mỗi khi core/ thay đổi.
#   scripts/apple-core.sh ios   → ios/Core/ViPiCore.xcframework, ios/Core/ViPiCoreFFI.swift
#   scripts/apple-core.sh mac   → Sources/ViPiCore.xcframework, Sources/ViPiCore/ViPiCoreFFI.swift
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:$PATH"
case "${1:-}" in
  ios)
    export IPHONEOS_DEPLOYMENT_TARGET=26.0
    TARGETS=(aarch64-apple-ios aarch64-apple-ios-sim)
    FEATURES=speech
    FRAMEWORK=$ROOT/ios/Core/ViPiCore.xcframework
    BINDINGS=$ROOT/ios/Core ;;
  mac)
    export MACOSX_DEPLOYMENT_TARGET=13.0
    TARGETS=(aarch64-apple-darwin x86_64-apple-darwin)
    FEATURES=
    FRAMEWORK=$ROOT/Sources/ViPiCore.xcframework
    BINDINGS=$ROOT/Sources/ViPiCore ;;
  *) echo "usage: scripts/apple-core.sh ios|mac" >&2; exit 2 ;;
esac
rustup target add "${TARGETS[@]}" >/dev/null 2>&1 || true

cd core
# thư viện được phát hành công khai: không để lộ đường dẫn của máy build
export RUSTFLAGS="--remap-path-prefix=$HOME=/home --remap-path-prefix=$ROOT=/vipi"
cargo build --release --features "uniffi,$FEATURES" "${TARGETS[@]/#/--target=}"
# uniffi đọc mô tả giao diện từ thư viện chưa strip của máy build
cargo build --features "uniffi,$FEATURES"
LIB=target/debug/libvipi_core.dylib
GEN=$(mktemp -d)
trap 'rm -rf "$GEN"' EXIT
cargo run -q --features "bindgen,$FEATURES" --bin uniffi-bindgen -- generate --library "$LIB" --language swift --out-dir "$GEN"

mkdir -p "$GEN/headers" "$GEN/mac" "$BINDINGS"
cp "$GEN/ViPiCoreFFIFFI.h" "$GEN/headers/"
# nn.rs gọi vDSP: app nào import module này thì tự link Accelerate
sed 's/^\( *\)export \*$/&\n\1link framework "Accelerate"/' "$GEN/ViPiCoreFFIFFI.modulemap" > "$GEN/headers/module.modulemap"
grep -q Accelerate "$GEN/headers/module.modulemap"
LIBS=("${TARGETS[@]/%//release/libvipi_core.a}")
LIBS=("${LIBS[@]/#/target/}")
if [ "$1" = mac ]; then
  lipo -create "${LIBS[@]}" -output "$GEN/mac/libvipi_core.a"
  LIBS=("$GEN/mac/libvipi_core.a")
fi
ARGS=()
for lib in "${LIBS[@]}"; do ARGS+=(-library "$lib" -headers "$GEN/headers"); done
rm -rf "$FRAMEWORK"
xcodebuild -create-xcframework "${ARGS[@]}" -output "$FRAMEWORK" >/dev/null
cp "$GEN/ViPiCoreFFI.swift" "$BINDINGS/"
echo "${FRAMEWORK#"$ROOT"/}, ${BINDINGS#"$ROOT"/}/ViPiCoreFFI.swift"
