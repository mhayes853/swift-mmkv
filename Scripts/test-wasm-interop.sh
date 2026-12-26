#!/usr/bin/env bash
# Checks that WebAssembly and this machine read the stores the other wrote.
#
# Usage: Scripts/test-wasm-interop.sh <swift-sdk>
set -euo pipefail
cd "$(dirname "$0")/.."

sdk="${1:?name an installed Swift SDK for WebAssembly}"
stores="$(mktemp -d)"
trap 'rm -rf "$stores"' EXIT
mkdir "$stores/native" "$stores/wasm"

# interop <native|wasm> <directory> <Writes|Reads>
interop() {
  local command=(swift test)
  if [[ $1 == wasm ]]; then command=(Scripts/test-wasm.sh "$sdk" --); fi
  # A filter that matches nothing passes, so look for the tests in the output.
  MHKV_INTEROP_DIRECTORY="$stores/$2" MHKV_INTEROP_BINDING_STORES=written-by-swift \
    "${command[@]}" --filter "BindingInteropTests.*$3" 2>&1 | tee "$stores/log"
  grep -qE "Test \"$3 .* with 2 test cases passed" "$stores/log"
}

interop native native Writes
interop wasm native Reads
interop wasm wasm Writes
interop native wasm Reads
echo "WebAssembly and this machine read each other's stores."
