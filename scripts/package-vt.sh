#!/usr/bin/env bash
# Collect the libghostty-vt release assets into a directory: the two shared
# libraries from the build jobs, a tarball of the C headers, BUILDINFO and
# SHA256SUMS. Build facts come in through the environment and the
# buildinfo-<platform> files the build jobs wrote.
set -euo pipefail

src="${1:?usage: package-vt.sh <ghostty checkout> <build outputs dir> <dist dir>}"
build="${2:?}"
dist="${3:?}"
: "${GHOSTTY_REF:?}" "${GHOSTTY_COMMIT:?}" "${ZIG_VERSION:?}" "${BUILD_COMMAND:?}"

platforms=(linux-arm64 darwin-arm64)

mkdir -p "$dist"
cp "$build/libghostty-vt-linux-arm64.so" "$dist/"
cp "$build/libghostty-vt-darwin-arm64.dylib" "$dist/"

# Both builds must come from the same tree and report the same version.
versions="$(for p in "${platforms[@]}"; do sed -n "s/^${p//-/_}_ghostty_version=//p" "$build/buildinfo-$p"; done | sort -u)"
if [[ "$(wc -l <<<"$versions")" -ne 1 || -z "$versions" ]]; then
  echo "builds report different or no versions: $versions" >&2
  exit 1
fi
# At a vt-X.Y.Z tag the library must report exactly X.Y.Z.
vt_tag="$(git -C "$src" tag --points-at HEAD 'vt-*' | head -n1)"
if [[ -n "$vt_tag" && "$versions" != "${vt_tag#vt-}" ]]; then
  echo "commit is tagged $vt_tag but the library reports $versions" >&2
  exit 1
fi
# The two libraries must export the same ghostty_* functions.
if ! diff -u "$build/symbols-linux-arm64.txt" "$build/symbols-darwin-arm64.txt"; then
  echo "linux and darwin libraries export different symbols" >&2
  exit 1
fi

# Headers as include/ghostty/vt.h and include/ghostty/vt/**/*.h, so that
# `-I include` finds <ghostty/vt.h>. Fixed owner, order and mtime (the
# commit time) make the tarball reproducible for a given commit.
mtime="$(git -C "$src" log -1 --format=%ct)"
(
  cd "$src"
  find include/ghostty/vt.h include/ghostty/vt -type f -name '*.h' | LC_ALL=C sort > "$OLDPWD/headers.txt"
)
tar -C "$src" --owner=0 --group=0 --numeric-owner --mtime="@$mtime" \
  --format=gnu --no-recursion -T headers.txt -cf - | gzip -n -9 > "$dist/libghostty-vt-include.tar.gz"
echo "headers: $(wc -l < headers.txt)"
tar -tzf "$dist/libghostty-vt-include.tar.gz"

{
  echo "ghostty_ref=$GHOSTTY_REF"
  echo "ghostty_commit=$GHOSTTY_COMMIT"
  echo "ghostty_vt_tag=${vt_tag:-none}"
  echo "ghostty_vt_version=$versions"
  echo "zig_version_pinned_by_ghostty=$ZIG_VERSION"
  echo "build_command=$BUILD_COMMAND -Dcpu=<per platform: see *_zig_cpu and *_build_command>"
  for p in "${platforms[@]}"; do
    grep -v "^${p//-/_}_ghostty_version=" "$build/buildinfo-$p"
  done
  echo "headers=include/ghostty/vt.h include/ghostty/vt/**/*.h ($(wc -l < headers.txt) files)"
  echo "exported_ghostty_symbols=$(wc -l < "$build/symbols-linux-arm64.txt" | tr -d ' ')"
  echo "builder_repository=${GITHUB_REPOSITORY:-unknown}"
  echo "builder_commit=${GITHUB_SHA:-unknown}"
  echo "builder_run=${GITHUB_SERVER_URL:-}/${GITHUB_REPOSITORY:-}/actions/runs/${GITHUB_RUN_ID:-}"
} > "$dist/BUILDINFO"
rm headers.txt

(
  cd "$dist"
  sha256sum libghostty-vt-linux-arm64.so libghostty-vt-darwin-arm64.dylib \
    libghostty-vt-include.tar.gz BUILDINFO > SHA256SUMS
)
cat "$dist/BUILDINFO"
cat "$dist/SHA256SUMS"
