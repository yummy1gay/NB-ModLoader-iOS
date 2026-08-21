#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
OUTPUT_DIR="${SCRIPT_DIR}/build"
SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"

mkdir -p "${OUTPUT_DIR}"

xcrun --sdk iphoneos clang++ \
  -arch arm64 \
  -isysroot "${SDK_PATH}" \
  -I"${SDK_PATH}/usr/include/libxml2" \
  -miphoneos-version-min=14.0 \
  -std=c++17 \
  -fobjc-arc \
  -Os \
  -fvisibility=hidden \
  -fvisibility-inlines-hidden \
  -dynamiclib \
  -install_name '@rpath/NullsModLoader.dylib' \
  -Wl,-dead_strip \
  "${SCRIPT_DIR}"/sources/*.mm \
  -framework Foundation \
  -framework UIKit \
  -framework CoreGraphics \
  -framework ImageIO \
  -framework UniformTypeIdentifiers \
  -framework Security \
  -framework WebKit \
  -lxml2 \
  -lz \
  -o "${OUTPUT_DIR}/NullsModLoader.dylib"

xcrun strip -x "${OUTPUT_DIR}/NullsModLoader.dylib"
codesign --force --sign - "${OUTPUT_DIR}/NullsModLoader.dylib"
echo "Built ${OUTPUT_DIR}/NullsModLoader.dylib"