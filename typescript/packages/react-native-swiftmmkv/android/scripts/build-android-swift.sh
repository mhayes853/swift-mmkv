#!/usr/bin/env bash
# Builds SwiftMMKVCDynamic for Android and copies it, along with the Swift runtime libraries it
# needs, into android/src/main/jniLibs/<abi>/ so Gradle & CMake can link and package it.
#
# Usage: android/scripts/build-android-swift.sh [arm64-v8a|x86_64]
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
pkg_root="$(cd "$script_dir/../.." && pwd)"
repo_root="$(cd "$pkg_root/../../.." && pwd)"

abi="${1:-arm64-v8a}"
case "$abi" in
  arm64-v8a) arch=aarch64 ;;
  x86_64) arch=x86_64 ;;
  *) echo "Unsupported ABI: $abi" >&2; exit 2 ;;
esac

triple="$arch-unknown-linux-android28"
swift="${SWIFT:-swift}"
output="$pkg_root/android/src/main/jniLibs/$abi"
include_dir="$pkg_root/android/src/main/cpp/include"

read -r major minor < <("$swift" --version 2>&1 | sed -n 's/.*Swift version \([0-9]*\)\.\([0-9]*\).*/\1 \2/p')
if [ -n "${SWIFT_SDK:-}" ] && { [ "${major:-0}" -gt 6 ] || [ "${minor:-0}" -ge 4 ]; }; then
  build=("$swift" build --package-path "$repo_root" -c release --disable-default-traits --product SwiftMMKVCDynamic --swift-sdk "$SWIFT_SDK" --triple "$triple")
else
  build=("$swift" build --package-path "$repo_root" -c release --disable-default-traits --product SwiftMMKVCDynamic --swift-sdk "$triple")
fi
"${build[@]}"
products=$("${build[@]}" --show-bin-path)

runtime=$(find "$HOME/Library/org.swift.swiftpm/swift-sdks" "$HOME/.swiftpm/swift-sdks" \
  "$HOME/.config/swiftpm/swift-sdks" -type d -path "*${SWIFT_SDK:-}*swift-$arch/android" \
  2> /dev/null | head -1 || true)
[ -n "$runtime" ] || { echo "Could not find the Swift SDK for Android's runtime." >&2; exit 1; }
sdk="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
ndk=$(ls "$sdk/ndk" 2> /dev/null | sort -t. -k1,1n -k2,2n -k3,3n | tail -1 || true)
readelf=$(find "$sdk/ndk/$ndk" -name llvm-readelf 2> /dev/null | head -1 || true)
[ -n "$readelf" ] || { echo "Could not find llvm-readelf in the Android NDK." >&2; exit 1; }

rm -rf "$output"
mkdir -p "$output" "$include_dir"
cp "$products/libSwiftMMKVCDynamic.so" "$output/"
cp "$repo_root/Sources/CSwiftMMKV/include/swiftmmkv.h" "$include_dir/swiftmmkv.h"

pending=("$output/libSwiftMMKVCDynamic.so")
while [ "${#pending[@]}" -gt 0 ]; do
  library="${pending[0]}"
  pending=("${pending[@]:1}")
  for needed in $("$readelf" -d "$library" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p'); do
    if [ -f "$runtime/$needed" ] && [ ! -f "$output/$needed" ] && [ "$needed" != libc++_shared.so ]; then
      cp "$runtime/$needed" "$output/"
      pending+=("$output/$needed")
    fi
  done
done
ls "$output"
