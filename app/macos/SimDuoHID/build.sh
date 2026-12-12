#!/bin/bash
# Builds simutil-duohid, the iPhone Duo HID bridge, for the iOS Simulator
# (arm64 + x86_64) into $1.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="$1"
BIN="$OUT_DIR/simutil-duohid"
mkdir -p "$OUT_DIR"

# Xcode's macOS build environment must not leak into an iphonesimulator compile.
unset SDKROOT MACOSX_DEPLOYMENT_TARGET IPHONEOS_DEPLOYMENT_TARGET

if [[ -f "$BIN" && "$BIN" -nt "$HERE/SimDuoHID.m" && "$BIN" -nt "$0" ]]; then
  exit 0
fi

xcrun --sdk iphonesimulator clang \
    -arch arm64 -arch x86_64 \
    -mios-simulator-version-min=17.0 \
    -isysroot "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
    -fobjc-arc \
    -framework Foundation \
    -framework IOKit \
    -o "$BIN" \
    "$HERE/SimDuoHID.m"
