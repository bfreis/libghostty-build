// Command smoke loads libghostty.dylib with purego (no cgo), calls
// ghostty_init and ghostty_info, and prints the version the library reports.
// It exits non-zero if any of that fails.
package main

import (
	"fmt"
	"os"
	"unsafe"

	"github.com/ebitengine/purego"
)

// info mirrors ghostty_info_s in include/ghostty.h.
type info struct {
	BuildMode  int32
	Version    *byte
	VersionLen uintptr
}

var buildModes = []string{"debug", "release-safe", "release-fast", "release-small"}

// libghostty may keep argv after ghostty_init returns, so it must stay
// reachable for the life of the process.
var (
	arg0 = []byte("libghostty-smoke\x00")
	argv = []*byte{&arg0[0], nil}
)

func main() {
	if len(os.Args) != 2 {
		fmt.Fprintln(os.Stderr, "usage: smoke /path/to/libghostty.dylib")
		os.Exit(2)
	}
	if err := run(os.Args[1]); err != nil {
		fmt.Fprintln(os.Stderr, "smoke test failed:", err)
		os.Exit(1)
	}
}

func run(path string) error {
	lib, err := purego.Dlopen(path, purego.RTLD_NOW|purego.RTLD_GLOBAL)
	if err != nil {
		return fmt.Errorf("dlopen %s: %w", path, err)
	}

	var ghosttyInit func(argc uintptr, argv unsafe.Pointer) int32
	var ghosttyInfo func() info
	if err := register(&ghosttyInit, lib, "ghostty_init"); err != nil {
		return err
	}
	if err := register(&ghosttyInfo, lib, "ghostty_info"); err != nil {
		return err
	}

	if rc := ghosttyInit(1, unsafe.Pointer(&argv[0])); rc != 0 {
		return fmt.Errorf("ghostty_init returned %d", rc)
	}

	got := ghosttyInfo()
	if got.Version == nil || got.VersionLen == 0 || got.VersionLen > 256 {
		return fmt.Errorf("ghostty_info returned an implausible version (ptr=%p len=%d)", got.Version, got.VersionLen)
	}
	mode := "unknown"
	if got.BuildMode >= 0 && int(got.BuildMode) < len(buildModes) {
		mode = buildModes[got.BuildMode]
	} else {
		return fmt.Errorf("ghostty_info returned unknown build mode %d", got.BuildMode)
	}

	fmt.Printf("version=%s\n", unsafe.String(got.Version, int(got.VersionLen)))
	fmt.Printf("build_mode=%s\n", mode)
	return nil
}

// register resolves name first so a missing symbol is an error, not a panic.
func register(fptr any, lib uintptr, name string) error {
	if _, err := purego.Dlsym(lib, name); err != nil {
		return fmt.Errorf("dlsym %s: %w", name, err)
	}
	purego.RegisterLibFunc(fptr, lib, name)
	return nil
}
