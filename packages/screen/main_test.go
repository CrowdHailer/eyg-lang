package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/base64"
	"fmt"
	"image/png"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/jezek/xgb"
	"github.com/jezek/xgb/xproto"
)

func TestDeniedBeforeDisplayAccess(t *testing.T) {
	s := screen{}
	for _, cmd := range []string{"capture", "click 3 5", "move 5 3", "type secret", "press Enter"} {
		if _, err := s.command(cmd); err == nil || !strings.Contains(err.Error(), "permission denied") {
			t.Fatalf("unexpected result for %q: %v", cmd, err)
		}
	}
	if _, err := permissions([]string{"capture", "unknown"}); err == nil {
		t.Fatal("accepted invalid grant")
	}
	for _, name := range []string{"", "localhost:1", "10.0.0.1:3", "/tmp/socket:0", ":-1", ":1.2"} {
		t.Setenv("DISPLAY", name)
		if err := run(context.Background(), []string{"local", "capture"}); err == nil || !strings.Contains(err.Error(), "explicit local DISPLAY") {
			t.Fatalf("unexpected result for %q: %v", name, err)
		}
	}
}

func TestInputValidation(t *testing.T) {
	s := screen{grants: grants{input: true}}
	for _, cmd := range []string{"press Ctrl+A", "type ", "type bad\ncmd", "type non-ASCII ✓", "type " + strings.Repeat("x", 1025), "click -1 0", "move 55", "click 3 4 5", "move 65536 0", "display :1"} {
		if _, err := s.command(cmd); err == nil {
			t.Fatalf("accepted %q", cmd)
		}
	}
}

// Each test helper runs as a real subprocess with its own working directory,
// Xauthority file and pipe lifetime, exactly as it would under either host.
func TestHelper(t *testing.T) {
	if args := os.Getenv("EYG_SCREEN_TEST"); args != "" {
		os.Args = append(os.Args[:1], strings.Fields(args)...)
		main()
		os.Exit(0)
	}
}

type helper struct {
	proc *os.Process
	name string
	auth string
	in   io.WriteCloser
	out  *bufio.Scanner
}

func start(t *testing.T, args string) *helper {
	t.Helper()
	if _, err := exec.LookPath("Xvfb"); err != nil {
		t.Skip("Xvfb is not installed")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	t.Cleanup(cancel)
	cmd := exec.CommandContext(ctx, os.Args[0], "-test.run=^TestHelper$")
	cmd.Dir = t.TempDir()
	cmd.Env = append(os.Environ(), "EYG_SCREEN_TEST="+args)
	cmd.Stderr = os.Stderr
	in, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	pipe, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	client := &helper{proc: cmd.Process, auth: filepath.Join(cmd.Dir, "Xauthority"), in: in, out: bufio.NewScanner(pipe)}
	t.Cleanup(func() {
		in.Close()
		if err := cmd.Wait(); err != nil {
			t.Error(err)
		}
		if _, err := os.Stat(client.auth); !os.IsNotExist(err) {
			t.Error("authorization file was not removed")
		}
	})
	client.out.Buffer(make([]byte, 4096), 6<<20)
	if !client.out.Scan() || !localDisplay.MatchString(client.out.Text()) {
		t.Fatalf("startup failed: %q", client.out.Text())
	}
	client.name = client.out.Text()
	return client
}

func (h *helper) request(t *testing.T, cmd, prefix string) string {
	t.Helper()
	if _, err := fmt.Fprintln(h.in, cmd); err != nil {
		t.Fatal(err)
	}
	if !h.out.Scan() || !strings.HasPrefix(h.out.Text(), prefix) {
		t.Fatalf("%q expected %q, got %.80q (%v)", cmd, prefix, h.out.Text(), h.out.Err())
	}
	return strings.TrimPrefix(h.out.Text(), prefix)
}

func TestIsolatedDisplays(t *testing.T) {
	view := start(t, "virtual capture")
	control := start(t, "virtual input")
	if view.name == control.name {
		t.Fatal("two sessions allocated the same display")
	}
	if stat, err := os.Stat(view.auth); err != nil || stat.Mode().Perm() != 0600 {
		t.Fatal("expected private Xauthority")
	}
	view.request(t, "type abc", "error screen input permission denied")
	control.request(t, "capture", "error screen capture permission denied")
	control.request(t, "click 1280 0", "error coordinates outside")
	for _, auth := range []string{os.DevNull, control.auth} {
		t.Setenv("XAUTHORITY", auth)
		if c, err := xgb.NewConnDisplay(view.name); err == nil {
			c.Close()
			t.Fatal("unsolicited X connection was accepted")
		}
	}

	t.Setenv("XAUTHORITY", view.auth)
	v, err := xgb.NewConnDisplay(view.name)
	if err != nil {
		t.Fatal(err)
	}
	defer v.Close()
	root := xproto.Setup(v).DefaultScreen(v).Root
	// Paint the first display red. A solid image also exercises BGR conversion.
	if err := xproto.ChangeWindowAttributesChecked(v, root, xproto.CwBackPixel, []uint32{0xff0000}).Check(); err != nil {
		t.Fatal(err)
	}
	if err := xproto.ClearAreaChecked(v, false, root, 0, 0, 0, 0).Check(); err != nil {
		t.Fatal(err)
	}
	t.Setenv("DISPLAY", view.name)
	local := start(t, "local capture")
	for _, h := range []*helper{view, local} {
		data := h.request(t, "capture", "png 1280 720 ")
		raw, err := base64.StdEncoding.DecodeString(data)
		if err != nil {
			t.Fatal(err)
		}
		img, err := png.Decode(bytes.NewReader(raw))
		if err != nil {
			t.Fatal(err)
		}
		r, g, b, _ := img.At(0, 0).RGBA()
		if r != 0xffff || g != 0 || b != 0 {
			t.Fatalf("unexpected pixel %x %x %x", r, g, b)
		}
	}
	t.Setenv("XAUTHORITY", control.auth)
	c, err := xgb.NewConnDisplay(control.name)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	other := xproto.Setup(c).DefaultScreen(c)
	window, err := xproto.NewWindowId(c)
	if err != nil {
		t.Fatal(err)
	}
	if err := xproto.CreateWindowChecked(c, other.RootDepth, window, other.Root, 0, 0, 200, 200, 0, xproto.WindowClassInputOutput, other.RootVisual, xproto.CwEventMask, []uint32{xproto.EventMaskButtonPress | xproto.EventMaskKeyPress}).Check(); err != nil {
		t.Fatal(err)
	}
	if err := xproto.MapWindowChecked(c, window).Check(); err != nil {
		t.Fatal(err)
	}
	control.request(t, "click 42 77", "ok")
	control.request(t, "type A", "ok")
	control.request(t, "press Enter", "ok")
	c.Sync()
	events := []byte{}
	for {
		ev, err := c.PollForEvent()
		if err != nil {
			t.Fatal(err)
		}
		if ev == nil {
			break
		}
		switch e := ev.(type) {
		case xproto.ButtonPressEvent:
			if e.RootX != 42 || e.RootY != 77 || e.Detail != 1 {
				t.Fatal("incorrect click")
			}
			events = append(events, 'c')
		case xproto.KeyPressEvent:
			events = append(events, 'k')
		}
	}
	if string(events) != "ckkk" {
		t.Fatalf("expected click, Shift, a, Enter, got %q", events)
	}
	pointer, err := xproto.QueryPointer(v, root).Reply()
	if err != nil || pointer.RootX == 42 || pointer.RootY == 77 {
		t.Fatal("input crossed displays")
	}
}

func TestStopWhileAwaitingRequest(t *testing.T) {
	client := start(t, "virtual capture")
	if err := client.proc.Signal(syscall.SIGTERM); err != nil {
		t.Fatal(err)
	}
	// Keep the write end open while checking cleanup.
	deadline := time.Now().Add(3 * time.Second)
	for {
		if _, err := os.Stat(client.auth); os.IsNotExist(err) {
			return
		}
		if time.Now().After(deadline) {
			t.Fatal("screen helper did not terminate on SIGTERM")
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func TestClicksTransferKeyboardFocusWithoutWindowManager(t *testing.T) {
	display := start(t, "virtual input")
	t.Setenv("XAUTHORITY", display.auth)
	t.Setenv("DISPLAY", display.name)
	local := start(t, "local input")
	conn, err := xgb.NewConnDisplay(display.name)
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	root := xproto.Setup(conn).DefaultScreen(conn).Root
	open := func(x int16) xproto.Window {
		id, err := xproto.NewWindowId(conn)
		if err != nil {
			t.Fatal(err)
		}
		if err := xproto.CreateWindowChecked(conn, 0, id, root, x, 20, 100, 100, 0, xproto.WindowClassInputOutput, 0, 0, nil).Check(); err != nil {
			t.Fatal(err)
		}
		if err := xproto.MapWindowChecked(conn, id).Check(); err != nil {
			t.Fatal(err)
		}
		return id
	}
	left, right := open(20), open(200)
	for _, host := range []*helper{local, display} {
		for _, next := range []struct {
			x    int
			want xproto.Window
		}{{50, left}, {250, right}, {50, left}} {
			host.request(t, fmt.Sprintf("click %d 50", next.x), "ok")
			focus, err := xproto.GetInputFocus(conn).Reply()
			if err != nil || focus.Focus != next.want {
				t.Fatalf("click did not focus %x: %v %v", next.want, focus, err)
			}
		}
	}
}
