#!/usr/bin/env bash
# Builds the example's WebAssembly module into web/.
#
# Usage: Examples/Browser/build.sh <swift-sdk>
set -euo pipefail
cd "$(dirname "$0")"

build=(-c release --swift-sdk "${1:?name an installed Swift SDK for WebAssembly}")
swift build "${build[@]}"
cp "$(swift build "${build[@]}" --show-bin-path)/BrowserExample.wasm" web/
