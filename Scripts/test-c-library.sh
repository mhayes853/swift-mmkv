#!/usr/bin/env bash
# Builds the C interface as a shared and as a static library, and links and runs a C program
# against each, as a binding in another language would.
#
# Usage: Scripts/test-c-library.sh
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
output="$root/.build/c-library"
if [ "$(uname -s)" = Darwin ]; then
  system=(-lc++ -lz -L/usr/lib/swift)
else
  system=(-lstdc++ -lz -lm -lpthread -ldl)
fi

shared="$("$root/Scripts/build-c-library.sh" --output "$output")"
if [ "$(uname -s)" = Linux ]; then
  # glibc 2.41 and later refuse to load a shared library that asks for an executable stack,
  # which one object without a .note.GNU-stack section is enough to make it do.
  stack="$(readelf --program-headers --wide "$shared" | grep GNU_STACK)"
  if echo "$stack" | grep -q RWE; then
    echo "The shared library asks for an executable stack: $stack" >&2
    exit 1
  fi
  # The library carries the Swift runtime, so that a binding ships nothing else.
  if ldd "$shared" | grep -i swift; then
    echo "The shared library needs a Swift runtime it does not carry." >&2
    exit 1
  fi
fi
"${CC:-cc}" "$root/Scripts/test-c-library.c" -I "$output" -L "$output" -lswiftmmkv \
  -Wl,-rpath,"$output" -o "$output/test-shared"
"$output/test-shared"
echo "A program linked with the shared library runs."

static="$("$root/Scripts/build-c-library.sh" --static --output "$output")"
"${CC:-cc}" "$root/Scripts/test-c-library.c" -I "$output" "$static" "${system[@]}" \
  -o "$output/test-static"
"$output/test-static"
echo "A program linked with the static library runs."
