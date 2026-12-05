#!/usr/bin/env bash
# Collect the release assets into a directory and write BUILDINFO and
# SHA256SUMS next to them. Build facts come in through the environment.
set -euo pipefail

src="${1:?usage: package.sh <ghostty checkout> <dist dir>}"
dist="${2:?}"
: "${GHOSTTY_REF:?}" "${GHOSTTY_COMMIT:?}" "${GHOSTTY_VERSION:?}" "${ZIG_VERSION:?}"
: "${DYLIB_BUILD_COMMAND:?}" "${XCFRAMEWORK_BUILD_COMMAND:?}" "${PATCH_SHA256:?}"

mkdir -p "$dist"
cp "$src/zig-out/lib/libghostty.dylib" "$dist/libghostty.dylib"
cp "$src/include/ghostty.h" "$dist/ghostty.h"
# ditto keeps symlinks and extended attributes, unlike a plain zip -r.
ditto -c -k --keepParent "$src/macos/GhosttyKit.xcframework" "$dist/GhosttyKit.xcframework.zip"

cat > "$dist/BUILDINFO" <<INFO
ghostty_ref=$GHOSTTY_REF
ghostty_commit=$GHOSTTY_COMMIT
ghostty_version=$GHOSTTY_VERSION
zig_version=$(zig version)
zig_version_pinned_by_ghostty=$ZIG_VERSION
xcode_version=$(xcodebuild -version | paste -sd' ' -)
xcode_path=$(xcode-select -p)
macos_sdk_version=$(xcrun -sdk macosx --show-sdk-version)
macos_version=$(sw_vers -productVersion) ($(sw_vers -buildVersion))
runner_image=${ImageOS:-unknown} ${ImageVersion:-unknown}
runner_arch=$(uname -m)
dylib_arch=$(lipo -archs "$dist/libghostty.dylib")
dylib_build_command=$DYLIB_BUILD_COMMAND
xcframework_build_command=$XCFRAMEWORK_BUILD_COMMAND
patch_sha256=$PATCH_SHA256
builder_repository=${GITHUB_REPOSITORY:-unknown}
builder_commit=${GITHUB_SHA:-unknown}
builder_run=${GITHUB_SERVER_URL:-}/${GITHUB_REPOSITORY:-}/actions/runs/${GITHUB_RUN_ID:-}
INFO

(cd "$dist" && shasum -a 256 libghostty.dylib ghostty.h GhosttyKit.xcframework.zip BUILDINFO > SHA256SUMS)
cat "$dist/BUILDINFO"
cat "$dist/SHA256SUMS"
