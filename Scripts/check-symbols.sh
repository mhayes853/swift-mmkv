#!/usr/bin/env bash
# Fails if the library's C code defines a strong global symbol without the `swiftmmkv` prefix.
#
# Usage: Scripts/check-symbols.sh [build-directory] [nm]
#
# Run after `swift build`. The C code is ported from MMKV, and a symbol under the name MMKV
# gives it would collide with the copy of MMKV that react-native-mmkv links into the same app.
# The fix is to rename it in `swift/Sources/CSwiftMMKVCrypto`.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
build="${1:-$root/.build}"
nm="${2:-nm}"

objects=()
while IFS= read -r object; do objects+=("$object"); done < <(
  find "$build" -name '*.o' -path '*CSwiftMMKVCrypto*' ! -path '*Tests*'
)
if [ "${#objects[@]}" -eq 0 ]; then
  echo "No CSwiftMMKVCrypto objects under $build. Run swift build first." >&2
  exit 2
fi

if "$nm" -gUm "${objects[0]}" 2>/dev/null | grep -q 'external'; then
  # Mach-O: `-m` spells out which definitions are weak.
  strong=$("$nm" -gUm "${objects[@]}" 2>/dev/null | grep 'external ' | grep -v 'weak ' \
    | awk '{print $NF}' || true)
else
  # ELF: weak definitions have the type letters W and V.
  strong=$("$nm" -g --defined-only "${objects[@]}" 2>/dev/null \
    | awk 'NF == 3 && $2 !~ /^[WwVv]$/ {print $3}' || true)
fi

unprefixed=$(printf '%s\n' "$strong" | grep -v 'swiftmmkv' | sort -u || true)
if [ -n "$unprefixed" ]; then
  echo "Global symbols in the library's C code without the swiftmmkv prefix:" >&2
  printf '%s\n' "$unprefixed" >&2
  exit 1
fi
echo "All $(printf '%s\n' "$strong" | sort -u | wc -l | tr -d ' ') strong C symbols are prefixed."
