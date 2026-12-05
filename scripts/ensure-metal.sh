#!/usr/bin/env bash
# Ghostty compiles its Metal shaders with `xcrun -sdk macosx metal` and embeds
# the resulting metallib. Since Xcode 26 the Metal toolchain is a separate
# download, so fetch it if the selected Xcode doesn't have it.
set -euo pipefail

probe() {
  xcrun -sdk macosx metal --version >/dev/null 2>&1
}

if ! probe; then
  echo "Metal toolchain not usable; downloading it"
  xcodebuild -downloadComponent MetalToolchain
  probe || { echo "Metal toolchain still not usable" >&2; exit 1; }
fi
xcrun -sdk macosx metal --version
