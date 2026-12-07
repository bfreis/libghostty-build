#!/usr/bin/env bash
# Put aro, the C compiler translate_c depends on, into a Ghostty checkout's
# package directory, fetched from GitHub rather than Codeberg.
#
# translate_c's build.zig.zon pins aro as git+https://codeberg.org/ziglang/arocc.
# Zig fetches it while configuring the build, and when Codeberg is down
# Zig 0.17.0 crashes ("Segmentation fault at address 0xaaaaaaaaaaaaaaaa")
# instead of reporting a fetch error. Ghostty's build.zig.zon lists aro
# with the same hash and the commit in its mirror URL; fetch that commit from
# github.com/Vexu/arocc and require Zig to compute exactly that hash, so the
# package is byte-for-byte what upstream pins. If upstream stops listing aro,
# there is nothing to do.
set -euo pipefail

src="${1:?usage: prefetch-aro.sh <ghostty checkout>}"
zon="$src/build.zig.zon"

block="$(sed -n '/^[[:space:]]*\.aro = \.{/,/}/p' "$zon")"
if [[ -z "$block" ]]; then
  echo "build.zig.zon lists no aro dependency; nothing to prefetch"
  exit 0
fi
hash="$(sed -nE 's/.*\.hash = "([^"]+)".*/\1/p' <<<"$block")"
rev="$(grep -oE 'aro-[0-9a-f]{40}' <<<"$block" | head -n1 | cut -c5-)"
if [[ -z "$hash" || -z "$rev" ]]; then
  echo "could not read aro's hash and commit from $zon" >&2
  echo "$block" >&2
  exit 1
fi
echo "aro: commit $rev, expected hash $hash"

got="$(cd "$src" && zig fetch "git+https://github.com/Vexu/arocc#$rev")"
echo "aro: fetched hash $got"
if [[ "$got" != "$hash" ]]; then
  echo "aro fetched from GitHub hashes to $got, not $hash" >&2
  exit 1
fi
