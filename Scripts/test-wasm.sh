#!/usr/bin/env bash
# Builds the tests for WebAssembly and runs them under Wasmtime.
#
# Usage: Scripts/test-wasm.sh <swift-sdk> [swift build arguments] [-- test arguments]
#
# If MHKV_INTEROP_DIRECTORY is set, the tests can write to it, as BindingInteropTests does.
set -euo pipefail
cd "$(dirname "$0")/.."

sdk="${1:?name an installed Swift SDK for WebAssembly}"
shift
build=(--swift-sdk "$sdk" --scratch-path .build/wasm)
while (($#)) && [[ $1 != -- ]]; do
  build+=("$1")
  shift
done
(($#)) && shift

# Only the tests: MHKVCDynamic is a shared library, which WebAssembly does not have.
swift build "${build[@]}" --product mhkvPackageTests
tests="$(swift build "${build[@]}" --show-bin-path)/mhkvPackageTests.xctest"

temporary="$(mktemp -d)"
trap 'rm -rf "$temporary"' EXIT
# The build directory holds the fixtures, which the tests look up by the path they were built at.
run=(--dir "$temporary::/tmp" --env TMPDIR=/tmp --dir "$PWD/.build")
if [[ -n ${MHKV_INTEROP_DIRECTORY:-} ]]; then
  run+=(--dir "$MHKV_INTEROP_DIRECTORY::/interop" --env MHKV_INTEROP_DIRECTORY=/interop)
  run+=(--env "MHKV_INTEROP_BINDING_STORES=${MHKV_INTEROP_BINDING_STORES:-}")
fi
wasmtime run "${run[@]}" "$tests" --testing-library swift-testing "$@"
