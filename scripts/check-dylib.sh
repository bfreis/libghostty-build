#!/usr/bin/env bash
# Check that libghostty.dylib is what the release promises, and write its
# exported ghostty_* symbols (nm -gU) to the given file:
#   - arm64 Mach-O dynamic library with a valid (ad-hoc) signature
#   - exports every function declared in ghostty.h
#   - has a compiled Metal library embedded
set -euo pipefail

dylib="${1:?usage: check-dylib.sh <libghostty.dylib> <ghostty.h> <symbols out>}"
header="${2:?}"
out="${3:?}"

file "$dylib"
lipo -archs "$dylib" | grep -qx 'arm64' || { echo "not an arm64-only dylib" >&2; exit 1; }
otool -hv "$dylib" | grep -q 'DYLIB' || { echo "not a dynamic library" >&2; exit 1; }
codesign --verify --verbose "$dylib"
otool -L "$dylib"

nm -gU "$dylib" | awk '{print $NF}' | sed 's/^_//' | grep '^ghostty_' | LC_ALL=C sort -u > "$out"
echo "exported ghostty_* symbols: $(wc -l < "$out" | tr -d ' ')"

# Function declarations in the header, as the compiler sees them on macOS.
# Callback typedefs look like `(*ghostty_x_cb)(`, so they don't match.
declared="$(mktemp)"
xcrun clang -E -P -x c "$header" \
  | grep -oE '(^|[^_[:alnum:]])ghostty_[a-z0-9_]+\(' \
  | grep -oE 'ghostty_[a-z0-9_]+' | LC_ALL=C sort -u > "$declared"
echo "functions declared in ghostty.h: $(wc -l < "$declared" | tr -d ' ')"
[[ -s "$declared" ]] || { echo "found no declarations in $header" >&2; exit 1; }

missing="$(LC_ALL=C comm -23 "$declared" "$out")"
if [[ -n "$missing" ]]; then
  echo "declared in ghostty.h but not exported by the dylib:" >&2
  echo "$missing" >&2
  exit 1
fi

# A metallib starts with the magic "MTLB"; the renderer @embedFile's it.
if ! LC_ALL=C grep -q 'MTLB' "$dylib"; then
  echo "no embedded metallib (MTLB magic) found in $dylib" >&2
  exit 1
fi
echo "embedded metallib found"
