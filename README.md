# libghostty-build

Builds [Ghostty](https://github.com/ghostty-org/ghostty)'s embedding library
for macOS on GitHub Actions and publishes it as release assets. Nothing else
lives here: building libghostty is the one step that needs a Mac with Xcode,
so this repository does that step and the consumers (for example a Go client
that loads the library with [purego](https://github.com/ebitengine/purego))
are built elsewhere.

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
emulation library.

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
