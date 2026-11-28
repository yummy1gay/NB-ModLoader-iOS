#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
OUTPUT_DIR="${SCRIPT_DIR}/build"

objc_string() {
  local value="$1"
  value="${value//\\/\\\\}"
  value="${value//\"/\\\"}"
  value="${value//$'\n'/\\n}"
  value="${value//$'\r'/\\r}"
  value="${value//$'\t'/\\t}"
  printf '@"%s"' "$value"
}

emit_build_info() {
  local header_path="$1"
  local header_dir
  header_dir="$(dirname -- "$header_path")"
  mkdir -p "$header_dir"
  local build_sha="${GITHUB_SHA:-$(git -C "$SCRIPT_DIR" rev-parse --verify HEAD 2>/dev/null || true)}"
  local repository_url=""
  if [[ -n "${GITHUB_SERVER_URL:-}" && -n "${GITHUB_REPOSITORY:-}" ]]; then
    repository_url="${GITHUB_SERVER_URL%/}/$GITHUB_REPOSITORY"
  fi
  {
    printf '#define NML_BUILD_TITLE %s\n' "$(objc_string "${NML_RELEASE_TITLE:-}")"
    printf '#define NML_BUILD_TAG %s\n' "$(objc_string "${NML_RELEASE_TAG:-}")"
    printf '#define NML_BUILD_SHA %s\n' "$(objc_string "$build_sha")"
    printf '#define NML_BUILD_REPOSITORY_URL %s\n' "$(objc_string "$repository_url")"
  } > "$header_path"

  local icon_path="${SCRIPT_DIR}/resources/placeholder_icon.png"
  local icon_header="${header_dir}/NMLPlaceholderIcon.h"
  if [[ -f "$icon_path" ]]; then
    {
      printf '#pragma once\n#include <stdint.h>\n\nstatic const uint8_t NMLPlaceholderIconPNG[] = {\n'
      od -An -v -tu1 "$icon_path" | tr -s ' \t\r\n' ',' | sed 's/^,//; s/,$//'
      printf '\n};\n'
    } > "$icon_header"
  else
    rm -f "$icon_header"
  fi
}

if [[ "${1:-}" == "--emit-build-info" ]]; then
  if [[ -z "${2:-}" ]]; then
    echo "usage: $0 [--emit-build-info <header-path>]" >&2
    exit 1
  fi
  emit_build_info "$2"
  exit 0
fi

SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
mkdir -p "${OUTPUT_DIR}"
emit_build_info "${OUTPUT_DIR}/NMLBuildInfo.h"

xcrun --sdk iphoneos clang++ \
  -arch arm64 \
  -isysroot "${SDK_PATH}" \
  -I"${SDK_PATH}/usr/include/libxml2" \
  -I"${OUTPUT_DIR}" \
  -miphoneos-version-min=14.0 \
  -std=c++17 \
  -fobjc-arc \
  -Wall \
  -Wextra \
  -Wno-deprecated-declarations \
  -Os \
  -fvisibility=hidden \
  -fvisibility-inlines-hidden \
  -dynamiclib \
  -install_name '@rpath/NullsModLoader.dylib' \
  -Wl,-dead_strip \
  "${SCRIPT_DIR}"/sources/*.mm \
  -framework Foundation \
  -framework UIKit \
  -framework QuartzCore \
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