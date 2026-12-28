#!/bin/bash
# يبني نواة Rust للآيفون أو المحاكي:  Scripts/build-core.sh [iphoneos|iphonesimulator]
set -euo pipefail
cd "$(dirname "$0")/.."
platform="${1:-iphoneos}"
case "$platform" in
  iphoneos) target=aarch64-apple-ios ;;
  iphonesimulator) target=aarch64-apple-ios-sim ;;
  *) echo "platform: iphoneos | iphonesimulator" >&2; exit 1 ;;
esac
rustup target add "$target"
export IPHONEOS_DEPLOYMENT_TARGET=18.0
cargo build --release --locked --lib --manifest-path core/Cargo.toml --target "$target"
mkdir -p "build/core/$platform"
cp "core/target/$target/release/libmasar_core.a" "build/core/$platform/"
