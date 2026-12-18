#!/usr/bin/env bash
# Builds the C interface as one library for a binding in another language, and prints its path.
#
# Usage: Scripts/build-c-library.sh [--static] [--output <directory>]
#
# The directory, .build/c-library by default, receives swiftmmkv.h and one of
#   libswiftmmkv.so or libswiftmmkv.dylib   a shared library, to load at run time
#   libswiftmmkv.a                          with --static, to link into the binding's binary
#
# The library is built for release and without Foundation, which the C interface does not use.
# No Linux has the Swift runtime, so on Linux the library carries it. Linking it also needs
#   Linux   z, m, pthread and dl, and stdc++, which the Swift runtime is written against
#   macOS   z, and the Swift runtime of the system in /usr/lib/swift
# which a shared library asks for by itself, and a static one leaves to whoever links it.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
kind=shared
output="$root/.build/c-library"
while [ $# -gt 0 ]; do
  case "$1" in
    --static) kind=static ;;
    --output) output="$2"; shift ;;
    *) echo "Usage: $0 [--static] [--output <directory>]" >&2; exit 2 ;;
  esac
  shift
done

system="$(uname -s)"
if [ "$kind" = static ]; then product=SwiftMMKVCStatic; else product=SwiftMMKVCDynamic; fi
arguments=(
  --package-path "$root" --scratch-path "$root/.build/c-library-build"
  --configuration release --disable-default-traits
)
if [ "$kind" = shared ] && [ "$system" = Linux ]; then
  # The name is recorded in whatever links the library, which looks for it under that name.
  arguments+=(-Xswiftc -static-stdlib -Xlinker -soname=libswiftmmkv.so)
fi

swift build "${arguments[@]}" --product "$product" >&2
built="$(swift build "${arguments[@]}" --show-bin-path)"

mkdir -p "$output"
cp "$root/swift/Sources/CSwiftMMKV/include/swiftmmkv.h" "$output/swiftmmkv.h"

if [ "$kind" = shared ] && [ "$system" = Darwin ]; then
  library="$output/libswiftmmkv.dylib"
  cp "$built/lib$product.dylib" "$library"
  install_name_tool -id @rpath/libswiftmmkv.dylib "$library"
elif [ "$kind" = shared ]; then
  library="$output/libswiftmmkv.so"
  cp "$built/lib$product.so" "$library"
  # Half of the library is symbols that nothing looks up by name.
  if command -v strip >/dev/null; then strip --strip-unneeded "$library"; fi
elif [ "$system" = Linux ]; then
  library="$output/libswiftmmkv.a"
  # The archive of the package holds none of the Swift runtime, so the parts of it that the
  # package uses are added. The package becomes one object first, together with the object
  # that registers a binary's Swift metadata: nothing refers to that one by name, so a linker
  # would leave it out of the binary if it were a member of its own.
  resources="$(swiftc -print-target-info | sed -n 's/.*"runtimeResourcePath": "\(.*\)".*/\1/p')"
  runtime="${resources}_static/linux"
  "${LD:-ld}" -r -o "$built/swiftmmkv.o" \
    --whole-archive "$built/lib$product.a" --no-whole-archive "$runtime/$(uname -m)/swiftrt.o"
  {
    echo "create $library"
    echo "addmod $built/swiftmmkv.o"
    for name in swiftObservation swiftSynchronization swift_Concurrency swiftGlibc swiftCore \
      dispatch BlocksRuntime; do
      echo "addlib $runtime/lib$name.a"
    done
    echo save
    echo end
  } | "${AR:-ar}" -M
else
  library="$output/libswiftmmkv.a"
  cp "$built/lib$product.a" "$library"
fi

echo "$library"
