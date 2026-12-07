# libghostty-build

Builds [Ghostty](https://github.com/ghostty-org/ghostty)'s embedding library
for macOS on GitHub Actions and publishes it as release assets. Nothing else
lives here: building libghostty is the one step that needs a Mac with Xcode,
so this repository does that step and the consumers (for example a Go client
that loads the library with [purego](https://github.com/ebitengine/purego))
are built elsewhere.

A second workflow builds [libghostty-vt](#libghostty-vt), Ghostty's
standalone terminal-emulation library, for linux/arm64 and darwin/arm64.

## What gets built

For one pinned Ghostty commit, the `build` workflow produces:

| Asset | What it is |
| --- | --- |
| `libghostty.dylib` | Dynamic library for macOS arm64 (minimum macOS 13, `ReleaseFast`) exporting the C API declared in `ghostty.h`. The Metal shaders are compiled at build time and embedded in the library. Ad-hoc signed by the linker; not notarized. |
| `ghostty.h` | `include/ghostty.h` from the same commit. |
| `GhosttyKit.xcframework.zip` | The static universal (arm64 + x86_64) xcframework, built from the unpatched tree with the command upstream's release workflow uses. A fallback for a Swift client. |
| `BUILDINFO` | `key=value` lines: Ghostty commit and version, Zig version, Xcode version, runner image, the build commands, and the run that produced the assets. |
| `SHA256SUMS` | SHA-256 of the four files above. |

Each build becomes a release tagged `ghostty-<first 7 characters of the Ghostty commit>`.
The release notes also list the `ghostty_*` symbols the dylib exports (`nm -gU`).

The workflow fails, and publishes nothing, unless all of this holds:

- the dylib is an arm64 Mach-O dynamic library with a valid signature;
- it exports every function declared in `ghostty.h`;
- it contains a compiled Metal library;
- a Go program built with `CGO_ENABLED=0` ([`smoke/`](smoke/main.go)) can
  `dlopen` it through purego, call `ghostty_init` and `ghostty_info`, and get a
  plausible version back.

`libghostty` here means the full embedding API (`ghostty_app_*`,
`ghostty_surface_*`, ...) that the macOS app uses. Upstream does not consider
that API stable. It is not `libghostty-vt`, the separately versioned terminal
emulation library, which has [its own workflow](#libghostty-vt).

## Triggering a build

Run the `build` workflow manually with a Ghostty commit SHA or tag:

```bash
gh workflow run build.yml --repo bfreis/libghostty-build -f ghostty_ref=v1.4.0
```

```bash
gh run watch --repo bfreis/libghostty-build
```

Prefer a tag when the commit has one: Ghostty derives its version string from
`git describe --exact-match --tags`, so a tagged ref reports `1.4.0` while the
same commit given as a SHA reports a development version.

A commit that already has a release is refused. Delete the release and its tag
first if you really want to rebuild it; the new assets will have different
checksums.

## Consuming the assets

```bash
gh release download ghostty-<short sha> --repo bfreis/libghostty-build --dir libghostty
```

```bash
cd libghostty && shasum -a 256 -c SHA256SUMS
```

On Linux, `sha256sum -c SHA256SUMS` does the same check.

Load the dylib by path (`dlopen("/path/to/libghostty.dylib")`, or
`purego.Dlopen`). Its install name is `@rpath/libghostty.dylib`, which only
matters if you link against it instead. A dylib downloaded with a browser gets
a quarantine attribute; `gh release download` does not add one.

## How the build works

1. Check out Ghostty at the requested ref and read the Zig version from
   `minimum_zig_version` in its `build.zig.zon`. That is the version upstream's
   Nix flake installs, and `build.zig` rejects any other minor version.
2. Select Xcode 27.1, the version upstream's release workflow selects, and make
   sure the Metal toolchain is installed.
3. Apply the patches in [`patches/`](patches) and run
   `zig build macos-dylib -Doptimize=ReleaseFast`.
4. Check the dylib ([`scripts/check-dylib.sh`](scripts/check-dylib.sh)) and run
   the smoke test.
5. Revert the patches, verify the tree is pristine, and run
   `zig build -Doptimize=ReleaseFast -Demit-macos-app=false`. This is the
   "Build GhosttyKit" step of upstream's release workflow without
   `-Dversion-string`.
6. Package the assets and create the release.

The Zig caches are stored with `actions/cache`, keyed by Zig version, Ghostty
commit and patch contents. Every action is pinned to a full commit SHA.

Two differences from upstream's own release build, both outside Ghostty's
source: upstream installs Zig through Nix, which adds a backported fix for
cross-compiling to iOS that these macOS-only targets never reach, while this
workflow uses the official Zig release; and upstream builds on its own
runners, while this workflow uses the GitHub-hosted `xcode-27` arm64 image.

## The patch

[`patches/0001-build-add-macos-dylib-step.patch`](patches/0001-build-add-macos-dylib-step.patch)
changes two build files and no source file.

Upstream's build already defines the shared library for every target
(`GhosttyLib.initShared` in `src/build/GhosttyLib.zig`), but `build.zig` only
installs it when the target is not Darwin:

```zig
// We shouldn't have this guard but we don't currently
// build on macOS this way ironically so we need to fix that.
if (!config.target.result.os.tag.isDarwin()) {
```

On macOS the only installed product is the static `GhosttyKit.xcframework`, so
an unmodified tree cannot produce a dylib. The patch does two things:

- In `build.zig` it adds an `else` branch with a `macos-dylib` step that
  installs the already-defined library as `zig-out/lib/libghostty.dylib`.
- In `GhosttyLib.initShared` it links the Metal framework on macOS. The Metal
  renderer and the Dear ImGui Metal backend reference Metal symbols, and
  nothing in the Zig build links the framework because upstream only links
  this code into the app with Xcode. Without it the dylib fails to link with
  undefined `MTL*` symbols.

It changes no Ghostty source file and no existing step. The job reverts it
before building the xcframework, so that is still built from the unpatched
tree.

If a future Ghostty commit moves that code, `git apply` fails and so does the
job; refresh the patch against the new build files.

## libghostty-vt

The `build-vt` workflow ([`.github/workflows/build-vt.yml`](.github/workflows/build-vt.yml))
builds libghostty-vt, Ghostty's standalone, separately versioned terminal
emulation library (`include/ghostty/vt.h`), as a shared library that a Go
program built with `CGO_ENABLED=0` can load with purego. It is independent of
the `build` workflow above. It applies one build-file patch to Ghostty, described [below](#the-vt-patch).

| Asset | What it is |
| --- | --- |
| `libghostty-vt-linux-arm64.so` | ELF shared library for linux/arm64, glibc, built for generic ARMv8-A (`-Dcpu=baseline`) and checked to contain no SVE instructions. Needs only `libc.so.6` and `libm.so.6`; the workflow fails if it needs a glibc symbol version newer than 2.41 (Debian 13). SONAME `libghostty-vt.so.1`. |
| `libghostty-vt-darwin-arm64.dylib` | Mach-O dynamic library for macOS arm64 (minimum macOS 13), built for the Apple M1 (`-Dcpu=apple_m1`) so it runs on every Apple Silicon Mac, linked by upstream with Apple's linker and ad-hoc signed; not notarized. Needs only `libSystem`. Install name `@rpath/libghostty-vt.1.dylib`. |
| `libghostty-vt-include.tar.gz` | The C headers from the same commit: `include/ghostty/vt.h` and `include/ghostty/vt/**/*.h`. |
| `BUILDINFO` | `key=value` lines: Ghostty ref, commit and vt tag, the library version, the build command, and per platform the `-Dcpu` value and full build command, the runner label and image, OS, Zig and Go versions, and SONAME / install name. |
| `SHA256SUMS` | SHA-256 of the four files above. |

Each build becomes a release tagged `ghostty-vt-<first 7 characters of the Ghostty commit>-portable`.
A commit that already has one is refused, as with the `build` workflow.

The `-portable` suffix marks builds with an explicit CPU baseline. The one
earlier release, `ghostty-vt-573c4a2`, was built without `-Dcpu`, so Zig
targeted the runner's own CPU (a Neoverse V2 with SVE) and its linux/arm64
library dies with SIGILL on arm64 machines without SVE. It is kept as it was;
use `ghostty-vt-573c4a2-portable` instead.

```bash
gh workflow run build-vt.yml --repo bfreis/libghostty-build -f ghostty_ref=vt-1.0.2
```

Give a `vt-*` tag, or the SHA of a commit that has one: the library takes its
version from the `vt-X.Y.Z` tag on the commit, and an untagged commit reports
`X.Y.Z-dev+<hash>`. The workflow fetches the `vt-*` tags even when given a SHA,
and fails if a tagged commit reports a different version.

### How the vt build works

1. Resolve the ref to a commit, refuse it if the release exists, and read the
   Zig version from `minimum_zig_version` in `build.zig.zon`.
2. On two GitHub-hosted runners, each building for itself (no cross
   compilation), run upstream's own option with an explicit CPU:
   `zig build -Demit-lib-vt -Doptimize=ReleaseFast -Dcpu=<cpu>`. Without
   `-Dcpu`, Zig builds for the CPU it runs on.
   - linux/arm64 on `ubuntu-24.04-arm` with `-Dcpu=baseline` (generic
     ARMv8-A). The library is linked with LLD and upstream's version
     script, which exports only `ghostty_*`.
   - darwin/arm64 on the same `xcode-27` image the `build` workflow uses,
     with `-Dcpu=apple_m1`. Upstream links the dylib with Apple's linker
     when the SDK is available.
   - Before building, [`scripts/prefetch-aro.sh`](scripts/prefetch-aro.sh)
     fetches aro (the C compiler behind translate_c) from
     `github.com/Vexu/arocc` at the commit upstream pins. translate_c pins it
     as a Codeberg git URL, and when Codeberg is down Zig 0.17.0 segfaults
     while configuring the build instead of reporting the fetch error. The
     script requires Zig to compute exactly the hash upstream pins, so the
     package is identical; it changes no Ghostty file.
3. Check each library ([`scripts/check-vt-lib.sh`](scripts/check-vt-lib.sh)):
   architecture, SONAME / install name, that its dependencies are only system
   libraries (so it loads by absolute path from any directory), the glibc
   symbol versions on Linux and the code signature on macOS, and that it
   exports every function `vt.h` declares (minus three `static inline`
   helpers) and exactly the symbols in upstream's ABI manifest
   `src/terminal/c/abi/symbols.txt`.
   On Linux, also disassemble the library
   ([`scripts/check-no-sve.sh`](scripts/check-no-sve.sh)) and fail on any
   instruction that uses an SVE register (`z0`-`z31`, `p0`-`p15`) or another
   SVE-only instruction (`rdvl`, `cntd`, ...).
4. Run the smoke test on the same runner. On Linux, run it a second time
   under `qemu-aarch64 -cpu neoverse-n1`, an emulated ARMv8.2-A CPU without
   SVE, after checking that its hwcaps report no SVE. The runner's own CPU
   has SVE, so only the emulated run shows the library works without it.
5. In a third job, package the assets
   ([`scripts/package-vt.sh`](scripts/package-vt.sh)), check that both
   builds report the same version and export the same symbols, and create
   the release. Nothing is published unless both builds and all three smoke
   test runs pass.

### The vt patch

[`patches-vt/0001-build-disable-highway-sve-targets-on-linux-aarch64.patch`](patches-vt/0001-build-disable-highway-sve-targets-on-linux-aarch64.patch)
changes one build file, `src/build/SharedDeps.zig`, and no source file.

Ghostty's UTF-8 decoder (`src/simd/vt.cpp`) uses Highway, which compiles a
copy of it for each SIMD target and picks one at run time from the CPU's
hwcaps. On linux/arm64 that includes four SVE copies (`N_SVE`, `N_SVE2`,
`N_SVE_256`, `N_SVE2_128`), whatever `-Dcpu` says: with `-Dcpu=baseline`
they were the only SVE code left, 230 instructions. Highway would only run
them on a CPU that reports SVE, but the release promises a library with no
SVE at all, so the patch adds those four targets to `HWY_DISABLED_TARGETS`
(as upstream already does for AVX-512 on x86_64) on linux/aarch64 only. The
decoder then uses NEON on every arm64 CPU. macOS builds are unchanged.

If a future Ghostty commit moves that code, `git apply` fails and so does
the job; refresh the patch against the new file.

### The vt smoke test

[`smoke-vt/`](smoke-vt/main.go) is a Go program built with `CGO_ENABLED=0`
and purego v0.11.3. It runs from `$RUNNER_TEMP`, not the build directory,
and loads the library only by its absolute path. Each signature in it is
copied from the headers at the built ref. It:

- checks `ghostty_build_info` reports a ReleaseFast build and prints
  `ghostty_version()`;
- creates an 80x24 terminal (`ghostty_terminal_new`), writes
  `hello \x1b[1mworld\x1b[0m\r\n` (`ghostty_terminal_vt_write`), formats the
  screen as plain text (`ghostty_formatter_terminal_new`,
  `ghostty_formatter_set(EMIT, PLAIN)`, `ghostty_formatter_format_alloc`) and
  requires `hello world` with no escape sequences;
- requires `ghostty_snapshot_encode_alloc` to return a non-empty buffer;
- passes a struct by value: `ghostty_terminal_scroll_viewport` with a
  `GhosttyTerminalScrollViewport` (24 bytes, passed by reference under the
  arm64 ABI) for TOP, ROW, DELTA in both directions and BOTTOM, checking the
  scrollbar offset after each, and requires an unknown tag to be rejected;
- passes and returns a float struct by value: a
  `ghostty_mouse_event_set_position` / `_get_position` round-trip of a
  `GhosttyMousePosition`;
- frees every buffer (`ghostty_free`) and handle it created.

### Consuming the vt assets

```bash
gh release download ghostty-vt-<short sha>-portable --repo bfreis/libghostty-build --dir libghostty-vt
```

```bash
cd libghostty-vt && sha256sum -c SHA256SUMS
```

On macOS, `shasum -a 256 -c SHA256SUMS` does the same check. Load the
library by absolute path (`purego.Dlopen("/abs/path/libghostty-vt-linux-arm64.so", ...)`).
The SONAME and install name only matter if you link against the file instead
of loading it; then rename it or add a symlink with that name.

## License

The scripts and workflow in this repository are glue around Ghostty. The
release assets are builds of Ghostty, which is distributed under the MIT
license:

```
MIT License

Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

The binaries also contain the third-party libraries Ghostty links statically;
their licenses are in the Ghostty source tree.
