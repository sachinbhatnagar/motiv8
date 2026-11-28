#!/usr/bin/env bash
# Builds motiv8-ffi for both Mac architectures, generates Swift bindings with
# UniFFI and packages everything as build/Motiv8Core.xcframework.
# Run directly, or let Xcode call it as a pre-build step.
set -euo pipefail

export PATH="$HOME/.cargo/bin:$PATH"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

PROFILE="${MOTIV8_PROFILE:-release}"
CARGO_FLAGS=(); [[ "$PROFILE" == "release" ]] && CARGO_FLAGS+=(--release)
TARGETS=(aarch64-apple-darwin x86_64-apple-darwin)
export MACOSX_DEPLOYMENT_TARGET=26.0

for t in "${TARGETS[@]}"; do
  cargo build -p motiv8-ffi --lib ${CARGO_FLAGS[@]+"${CARGO_FLAGS[@]}"} --target "$t"
done

OUT="$ROOT/build"
GEN="$ROOT/apps/Motiv8/Generated"
HDR="$OUT/headers"
rm -rf "$OUT/Motiv8Core.xcframework" "$HDR"
mkdir -p "$OUT/universal" "$GEN" "$HDR"

lipo -create \
  "target/aarch64-apple-darwin/$PROFILE/libmotiv8_ffi.a" \
  "target/x86_64-apple-darwin/$PROFILE/libmotiv8_ffi.a" \
  -output "$OUT/universal/libmotiv8_ffi.a"

cargo run -q -p uniffi-bindgen -- generate \
  --library "target/aarch64-apple-darwin/$PROFILE/libmotiv8_ffi.dylib" \
  --language swift --out-dir "$OUT/swift"

cp "$OUT/swift/"*.swift "$GEN/"
cp "$OUT/swift/"*.h "$HDR/"
cp "$OUT/swift/"*.modulemap "$HDR/module.modulemap"
# Hand-written C surface for the realtime denoiser, imported in Swift as M8Denoise.
cp "$ROOT/crates/motiv8-ffi/include/m8denoise.h" "$HDR/"
printf '\nmodule M8Denoise {\n    header "m8denoise.h"\n    export *\n}\n' >> "$HDR/module.modulemap"

xcodebuild -create-xcframework \
  -library "$OUT/universal/libmotiv8_ffi.a" -headers "$HDR" \
  -output "$OUT/Motiv8Core.xcframework" >/dev/null

# The DFN3 model ships once as an app resource (not inside each architecture).
MODEL="$(cargo metadata --format-version 1 | python3 -c 'import json,sys,os
m=json.load(sys.stdin)
p=next(p for p in m["packages"] if p["name"]=="deep_filter")
print(os.path.normpath(os.path.join(os.path.dirname(p["manifest_path"]),"../models/DeepFilterNet3_onnx.tar.gz")))')"
cp "$MODEL" "$GEN/DeepFilterNet3_onnx.tar.gz"

echo "Built $OUT/Motiv8Core.xcframework and $GEN/motiv8_ffi.swift"
