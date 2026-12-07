// Command smoke-vt loads libghostty-vt with purego (no cgo) and exercises
// the parts of its C API a Go consumer relies on: creating a terminal,
// feeding it VT bytes, formatting the screen as plain text, encoding a
// snapshot, and passing and returning structs by value. It exits non-zero
// if anything fails.
//
// Every signature below is copied from include/ghostty/vt/*.h at the ref the
// workflow builds; the header each one comes from is named next to it.
package main

import (
	"bytes"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"unsafe"

	"github.com/ebitengine/purego"
)

// GhosttyResult (types.h).
const ghosttySuccess int32 = 0

// GhosttyFormatterFormat (types.h) and GhosttyFormatterOption (formatter.h).
const (
	formatterFormatPlain int32 = 0
	formatterOptEmit     int32 = 1
)

// GhosttyOptimizeMode and GhosttyBuildInfo (build_info.h).
const (
	optimizeReleaseFast int32 = 3
	buildInfoOptimize   int32 = 4
)

// GhosttyTerminalData (terminal.h).
const terminalDataScrollbar int32 = 9

// GhosttyTerminalScrollViewportTag (terminal.h).
const (
	scrollViewportTop    int32 = 0
	scrollViewportBottom int32 = 1
	scrollViewportDelta  int32 = 2
	scrollViewportRow    int32 = 3
)

// scrollViewport mirrors GhosttyTerminalScrollViewport (terminal.h): an int
// enum tag followed by a union whose largest member is uint64_t[2]. The
// union is 8-byte aligned, so 4 bytes of padding follow the tag. The struct
// is 24 bytes, which the arm64 ABI passes by reference to a caller copy.
type scrollViewport struct {
	Tag   int32
	_     [4]byte
	Value [2]uint64 // intptr_t delta / size_t row live in Value[0]
}

// scrollbar mirrors GhosttyTerminalScrollbar (terminal.h).
type scrollbar struct {
	Total  uint64
	Offset uint64
	Len    uint64
}

// mousePosition mirrors GhosttyMousePosition (mouse/event.h): two floats,
// an 8-byte homogeneous float aggregate passed and returned in s0/s1.
type mousePosition struct {
	X float32
	Y float32
}

type api struct {
	version     func() string
	buildInfo   func(data int32, out unsafe.Pointer) int32
	free        func(alloc unsafe.Pointer, ptr unsafe.Pointer, n uintptr)
	termNew     func(alloc unsafe.Pointer, term *uintptr, cols, rows uint16) int32
	termFree    func(term uintptr)
	termVtWrite func(term uintptr, data unsafe.Pointer, n uintptr)
	termGet     func(term uintptr, data int32, out unsafe.Pointer) int32
	termScroll  func(term uintptr, behavior scrollViewport) int32
	fmtNew      func(alloc unsafe.Pointer, f *uintptr, term uintptr) int32
	fmtSet      func(f uintptr, opt int32, value unsafe.Pointer) int32
	fmtAlloc    func(f uintptr, alloc unsafe.Pointer, outPtr *unsafe.Pointer, outLen *uintptr) int32
	fmtFree     func(f uintptr)
	snapAlloc   func(term uintptr, alloc unsafe.Pointer, outPtr *unsafe.Pointer, outLen *uintptr) int32
	mouseNew    func(alloc unsafe.Pointer, ev *uintptr) int32
	mouseFree   func(ev uintptr)
	mouseSetPos func(ev uintptr, pos mousePosition) int32
	mouseGetPos func(ev uintptr) mousePosition
}

func main() {
	if len(os.Args) != 2 {
		fmt.Fprintln(os.Stderr, "usage: smoke-vt /absolute/path/to/libghostty-vt")
		os.Exit(2)
	}
	if err := run(os.Args[1]); err != nil {
		fmt.Fprintln(os.Stderr, "FAIL:", err)
		os.Exit(1)
	}
	fmt.Println("PASS")
}

func run(path string) error {
	if !filepath.IsAbs(path) {
		return fmt.Errorf("library path %q is not absolute", path)
	}
	wd, _ := os.Getwd()
	fmt.Printf("cwd=%s\n", wd)

	lib, err := purego.Dlopen(path, purego.RTLD_NOW|purego.RTLD_LOCAL)
	if err != nil {
		return fmt.Errorf("dlopen %s: %w", path, err)
	}
	fmt.Printf("dlopen ok: %s\n", path)
	defer purego.Dlclose(lib)

	var a api
	for name, fptr := range map[string]any{
		"ghostty_version":                  &a.version,
		"ghostty_build_info":               &a.buildInfo,
		"ghostty_free":                     &a.free,
		"ghostty_terminal_new":             &a.termNew,
		"ghostty_terminal_free":            &a.termFree,
		"ghostty_terminal_vt_write":        &a.termVtWrite,
		"ghostty_terminal_get":             &a.termGet,
		"ghostty_terminal_scroll_viewport": &a.termScroll,
		"ghostty_formatter_terminal_new":   &a.fmtNew,
		"ghostty_formatter_set":            &a.fmtSet,
		"ghostty_formatter_format_alloc":   &a.fmtAlloc,
		"ghostty_formatter_free":           &a.fmtFree,
		"ghostty_snapshot_encode_alloc":    &a.snapAlloc,
		"ghostty_mouse_event_new":          &a.mouseNew,
		"ghostty_mouse_event_free":         &a.mouseFree,
		"ghostty_mouse_event_set_position": &a.mouseSetPos,
		"ghostty_mouse_event_get_position": &a.mouseGetPos,
	} {
		if _, err := purego.Dlsym(lib, name); err != nil {
			return fmt.Errorf("dlsym %s: %w", name, err)
		}
		purego.RegisterLibFunc(fptr, lib, name)
	}

	fmt.Printf("ghostty_version=%s\n", a.version())
	var optimize int32 = -1
	if rc := a.buildInfo(buildInfoOptimize, unsafe.Pointer(&optimize)); rc != ghosttySuccess {
		return fmt.Errorf("ghostty_build_info(OPTIMIZE) returned %d", rc)
	}
	fmt.Printf("optimize=%d\n", optimize)
	if optimize != optimizeReleaseFast {
		return fmt.Errorf("library is not ReleaseFast (optimize=%d)", optimize)
	}

	return errors.Join(
		step("terminal + formatter", func() error { return formatHello(&a) }),
		step("snapshot", func() error { return snapshot(&a) }),
		step("scroll viewport (24-byte struct arg)", func() error { return scrollTest(&a) }),
		step("mouse position (float struct arg + return)", func() error { return mouseTest(&a) }),
	)
}

func step(name string, f func() error) error {
	if err := f(); err != nil {
		fmt.Printf("[FAIL] %s: %v\n", name, err)
		return fmt.Errorf("%s: %w", name, err)
	}
	fmt.Printf("[ ok ] %s\n", name)
	return nil
}

// newTerminal creates an 80x24 terminal with the default allocator (NULL).
func newTerminal(a *api) (uintptr, error) {
	var term uintptr
	if rc := a.termNew(nil, &term, 80, 24); rc != ghosttySuccess {
		return 0, fmt.Errorf("ghostty_terminal_new returned %d", rc)
	}
	if term == 0 {
		return 0, errors.New("ghostty_terminal_new returned a NULL terminal")
	}
	return term, nil
}

func write(a *api, term uintptr, s string) {
	b := []byte(s)
	a.termVtWrite(term, unsafe.Pointer(&b[0]), uintptr(len(b)))
}

// takeAlloc copies a buffer the library allocated with the default
// allocator and frees it with ghostty_free.
func takeAlloc(a *api, ptr unsafe.Pointer, n uintptr) []byte {
	var out []byte
	if ptr != nil && n > 0 {
		out = bytes.Clone(unsafe.Slice((*byte)(ptr), n))
	}
	a.free(nil, ptr, n)
	return out
}

func formatHello(a *api) error {
	term, err := newTerminal(a)
	if err != nil {
		return err
	}
	defer a.termFree(term)

	write(a, term, "hello \x1b[1mworld\x1b[0m\r\n")

	var f uintptr
	if rc := a.fmtNew(nil, &f, term); rc != ghosttySuccess || f == 0 {
		return fmt.Errorf("ghostty_formatter_terminal_new returned %d (formatter=%#x)", rc, f)
	}
	defer a.fmtFree(f)

	emit := formatterFormatPlain
	if rc := a.fmtSet(f, formatterOptEmit, unsafe.Pointer(&emit)); rc != ghosttySuccess {
		return fmt.Errorf("ghostty_formatter_set(EMIT, PLAIN) returned %d", rc)
	}

	var ptr unsafe.Pointer
	var n uintptr
	if rc := a.fmtAlloc(f, nil, &ptr, &n); rc != ghosttySuccess {
		return fmt.Errorf("ghostty_formatter_format_alloc returned %d", rc)
	}
	text := string(takeAlloc(a, ptr, n))
	fmt.Printf("    formatted (%d bytes): %q\n", n, text)
	if !strings.Contains(text, "hello world") {
		return fmt.Errorf("formatted text %q does not contain \"hello world\"", text)
	}
	if strings.Contains(text, "\x1b") {
		return fmt.Errorf("plain output contains an escape sequence: %q", text)
	}
	return nil
}

func snapshot(a *api) error {
	term, err := newTerminal(a)
	if err != nil {
		return err
	}
	defer a.termFree(term)
	write(a, term, "hello \x1b[1mworld\x1b[0m\r\n")

	var ptr unsafe.Pointer
	var n uintptr
	if rc := a.snapAlloc(term, nil, &ptr, &n); rc != ghosttySuccess {
		return fmt.Errorf("ghostty_snapshot_encode_alloc returned %d", rc)
	}
	data := takeAlloc(a, ptr, n)
	fmt.Printf("    snapshot: %d bytes, first bytes % x\n", len(data), data[:min(len(data), 16)])
	if len(data) == 0 {
		return errors.New("ghostty_snapshot_encode_alloc returned no bytes")
	}
	return nil
}

func getScrollbar(a *api, term uintptr) (scrollbar, error) {
	var sb scrollbar
	if rc := a.termGet(term, terminalDataScrollbar, unsafe.Pointer(&sb)); rc != ghosttySuccess {
		return sb, fmt.Errorf("ghostty_terminal_get(SCROLLBAR) returned %d", rc)
	}
	return sb, nil
}

// scrollTest fills scrollback, then moves the viewport with each tag and
// checks the scrollbar offset the terminal reports afterwards.
func scrollTest(a *api) error {
	term, err := newTerminal(a)
	if err != nil {
		return err
	}
	defer a.termFree(term)

	var sb strings.Builder
	for i := range 100 {
		fmt.Fprintf(&sb, "line %d\r\n", i)
	}
	write(a, term, sb.String())

	bottom, err := getScrollbar(a, term)
	if err != nil {
		return err
	}
	fmt.Printf("    after 100 lines: total=%d offset=%d len=%d\n", bottom.Total, bottom.Offset, bottom.Len)
	if bottom.Len != 24 || bottom.Total <= bottom.Len || bottom.Offset != bottom.Total-bottom.Len {
		return fmt.Errorf("unexpected scrollbar at bottom: %+v", bottom)
	}

	cases := []struct {
		name string
		arg  scrollViewport
		want uint64
	}{
		{"TOP", scrollViewport{Tag: scrollViewportTop}, 0},
		{"ROW 10", scrollViewport{Tag: scrollViewportRow, Value: [2]uint64{10}}, 10},
		{"DELTA -3", scrollViewport{Tag: scrollViewportDelta, Value: [2]uint64{int64ToBits(-3)}}, 7},
		{"DELTA +5", scrollViewport{Tag: scrollViewportDelta, Value: [2]uint64{5}}, 12},
		{"BOTTOM", scrollViewport{Tag: scrollViewportBottom}, bottom.Offset},
	}
	for _, c := range cases {
		if rc := a.termScroll(term, c.arg); rc != ghosttySuccess {
			return fmt.Errorf("ghostty_terminal_scroll_viewport(%s) returned %d", c.name, rc)
		}
		got, err := getScrollbar(a, term)
		if err != nil {
			return err
		}
		fmt.Printf("    scroll %-8s -> offset=%d (want %d)\n", c.name, got.Offset, c.want)
		if got.Offset != c.want {
			return fmt.Errorf("scroll %s: offset %d, want %d", c.name, got.Offset, c.want)
		}
	}

	// An unknown tag must be rejected, which shows the tag reached the
	// library intact rather than as garbage that happened to work.
	if rc := a.termScroll(term, scrollViewport{Tag: 1000}); rc == ghosttySuccess {
		return errors.New("ghostty_terminal_scroll_viewport accepted unknown tag 1000")
	} else {
		fmt.Printf("    scroll tag=1000 -> %d (rejected, as documented)\n", rc)
	}
	return nil
}

func int64ToBits(v int64) uint64 { return uint64(v) }

func mouseTest(a *api) error {
	var ev uintptr
	if rc := a.mouseNew(nil, &ev); rc != ghosttySuccess || ev == 0 {
		return fmt.Errorf("ghostty_mouse_event_new returned %d (event=%#x)", rc, ev)
	}
	defer a.mouseFree(ev)

	for _, want := range []mousePosition{{12.5, 34.25}, {-1.5, 1e6}} {
		if rc := a.mouseSetPos(ev, want); rc != ghosttySuccess {
			return fmt.Errorf("ghostty_mouse_event_set_position(%v) returned %d", want, rc)
		}
		got := a.mouseGetPos(ev)
		fmt.Printf("    set %+v -> get %+v\n", want, got)
		if got != want {
			return fmt.Errorf("position round-trip: set %+v, got %+v", want, got)
		}
	}
	return nil
}
