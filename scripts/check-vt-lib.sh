#!/usr/bin/env bash
# Check that a libghostty-vt shared library is what the vt release promises,
# and write its exported ghostty_* symbols to the given file:
#   - an arm64 shared library for the OS this runs on (ELF .so or Mach-O dylib)
#   - its own name (ELF SONAME / Mach-O install name) and its dependencies
#     are only system libraries, so it loads by absolute path from anywhere
#   - on Linux, the newest glibc symbol version it needs is at most
#     MAX_GLIBC (default 2.41, Debian 13)
#   - on macOS, a valid (ad-hoc) code signature
#   - it exports every function declared in include/ghostty/vt.h
set -euo pipefail

lib="${1:?usage: check-vt-lib.sh <library> <ghostty checkout> <symbols out>}"
src="${2:?}"
out="${3:?}"
max_glibc="${MAX_GLIBC:-2.41}"

file -L "$lib"

case "$(uname -s)" in
  Linux)
    file -L "$lib" | grep -q 'ELF 64-bit LSB shared object, ARM aarch64' \
      || { echo "not an aarch64 ELF shared object" >&2; exit 1; }
    readelf -d "$lib" | grep -E 'SONAME|NEEDED|RPATH|RUNPATH' || true
    if readelf -d "$lib" | grep -qE 'RPATH|RUNPATH'; then
      echo "library has an RPATH/RUNPATH; expected none" >&2
      exit 1
    fi
    # Every NEEDED entry must be a glibc library (or the dynamic loader).
    bad="$(readelf -d "$lib" | sed -nE 's/.*\(NEEDED\).*\[(.*)\]/\1/p' \
      | grep -vE '^(libc|libm|libdl|libpthread|librt)\.so\.[0-9]+$|^ld-linux-aarch64\.so\.1$' || true)"
    if [[ -n "$bad" ]]; then
      echo "library needs non-glibc libraries:" >&2
      echo "$bad" >&2
      exit 1
    fi
    newest="$(objdump -T "$lib" | grep -oE 'GLIBC_[0-9]+(\.[0-9]+)+' | sed 's/GLIBC_//' | sort -uV | tail -n1)"
    echo "newest GLIBC symbol version required: ${newest:-none}"
    if [[ -n "$newest" && "$(printf '%s\n%s\n' "$newest" "$max_glibc" | sort -V | tail -n1)" != "$max_glibc" ]]; then
      echo "needs GLIBC_$newest, newer than $max_glibc" >&2
      exit 1
    fi
    nm -D --defined-only "$lib" | awk '{print $NF}' | sed 's/@.*//' \
      | grep '^ghostty_' | LC_ALL=C sort -u > "$out"
    cc=(cc)
    ;;
  Darwin)
    lipo -archs "$lib" | grep -qx 'arm64' || { echo "not an arm64-only dylib" >&2; exit 1; }
    otool -hv "$lib" | grep -q 'DYLIB' || { echo "not a dynamic library" >&2; exit 1; }
    codesign --verify --verbose "$lib"
    echo "install name: $(otool -D "$lib" | tail -n +2)"
    otool -L "$lib"
    # Dependencies other than the install name itself must be system
    # libraries, which dyld finds without any rpath.
    bad="$(otool -L "$lib" | tail -n +3 | awk '{print $1}' | grep -vE '^/usr/lib/|^/System/Library/' || true)"
    if [[ -n "$bad" ]]; then
      echo "dylib depends on non-system libraries:" >&2
      echo "$bad" >&2
      exit 1
    fi
    nm -gU "$lib" | awk '{print $NF}' | sed 's/^_//' | grep '^ghostty_' | LC_ALL=C sort -u > "$out"
    cc=(xcrun clang)
    ;;
  *)
    echo "unsupported OS $(uname -s)" >&2
    exit 1
    ;;
esac
echo "exported ghostty_* symbols: $(wc -l < "$out" | tr -d ' ')"

# Function declarations in vt.h, as the compiler sees them on this OS.
# Callback typedefs look like `(*GhosttyFn)(`, so they don't match. The
# header defines a few helpers as static inline (ghostty_mode_new, ...);
# those are not library symbols, so they are left out.
pre="$(mktemp)"
"${cc[@]}" -E -P -x c -I "$src/include" "$src/include/ghostty/vt.h" > "$pre"
inline="$(mktemp)"
grep -E '^static inline ' "$pre" | grep -oE 'ghostty_[a-z0-9_]+\(' | tr -d '(' | LC_ALL=C sort -u > "$inline"
declared="$(mktemp)"
grep -oE '(^|[^_[:alnum:]])ghostty_[a-z0-9_]+\(' "$pre" \
  | grep -oE 'ghostty_[a-z0-9_]+' | LC_ALL=C sort -u \
  | LC_ALL=C comm -23 - "$inline" > "$declared"
echo "static inline helpers in ghostty/vt.h (not exported): $(paste -sd' ' "$inline")"
echo "functions declared in ghostty/vt.h: $(wc -l < "$declared" | tr -d ' ')"
[[ -s "$declared" ]] || { echo "found no declarations in vt.h" >&2; exit 1; }

missing="$(LC_ALL=C comm -23 "$declared" "$out")"
if [[ -n "$missing" ]]; then
  echo "declared in ghostty/vt.h but not exported by the library:" >&2
  echo "$missing" >&2
  exit 1
fi
echo "every declared function is exported"

# Upstream keeps the list of exported symbols in its ABI manifest; the
# library must export exactly that list.
manifest="$src/src/terminal/c/abi/symbols.txt"
if [[ -f "$manifest" ]]; then
  if ! diff -u <(LC_ALL=C sort -u "$manifest") "$out"; then
    echo "exports differ from upstream's $manifest" >&2
    exit 1
  fi
  echo "exports match upstream's ABI manifest ($(wc -l < "$manifest" | tr -d ' ') symbols)"
fi
