#!/usr/bin/env bash
# Copies MMKV's C++ core at a given tag into Reference/Sources/CMMKVReference/mmkv.
#
# Usage: Reference/Scripts/vendor-mmkv.sh v2.4.3
#
# The copy is unmodified. Everything the reference package needs to change about the core
# (symbol names, platform selection, assembler flags) is done from its Package.swift and the
# files next to `mmkv/`.
set -euo pipefail

tag="${1:?usage: vendor-mmkv.sh <tag>}"
root="$(cd "$(dirname "$0")/.." && pwd)"
destination="$root/Sources/CMMKVReference/mmkv"
checkout="$(mktemp -d)"
trap 'rm -rf "$checkout"' EXIT

git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$tag" https://github.com/Tencent/MMKV "$checkout"

rm -rf "$destination"
mkdir -p "$destination"
cp -R "$checkout/Core/." "$destination/"
cp "$checkout/LICENSE.TXT" "$destination/LICENSE.TXT"

# Build files for other build systems, the standalone C bridge (the package has its own), the
# embedded zlib (only used on Windows), and the Objective-C++ and Windows sources.
(
  cd "$destination"
  rm -rf Core.xcodeproj core.vcxproj core.vcxproj.filters CMakeLists.txt crc32/CMakeLists.txt \
    cbridge crc32/zlib fakeinclude
  rm -f ./*_OSX.cpp ./*_Win32.cpp
)

printf '%s\n' "$tag" > "$root/Sources/CMMKVReference/mmkv.version"
echo "Vendored MMKV $tag into ${destination#"$root"/}"
