#!/usr/bin/env bash
# Print the Zig version a Ghostty checkout pins (minimum_zig_version in
# build.zig.zon). Upstream's Nix flake installs exactly this version, and
# build.zig refuses a different major.minor.
set -euo pipefail

src="${1:?usage: zig-version.sh <ghostty checkout>}"
version="$(sed -nE 's/^[[:space:]]*\.minimum_zig_version[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "$src/build.zig.zon" | head -n1)"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "could not read minimum_zig_version from $src/build.zig.zon (got '$version')" >&2
  exit 1
fi
echo "$version"
