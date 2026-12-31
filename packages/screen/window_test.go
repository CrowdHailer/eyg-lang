package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/binary"
	"image/png"
	"io"
	"os"
	"os/exec"
	"testing"
	"time"
)

type windowClient struct {
	in      io.WriteCloser
	out     io.Reader
	process *exec.Cmd
}

func windowHelper(t *testing.T, display *helper, x, y, width, height uint32) *windowClient {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	t.Cleanup(cancel)
	command := exec.CommandContext(ctx, os.Args[0], "-test.run=^TestHelper$")
	command.Env = append(os.Environ(), "EYG_SCREEN_TEST=window", "DISPLAY="+display.name, "XAUTHORITY="+display.auth)
	in, err := command.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	out, err := command.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := command.Start(); err != nil {
		t.Fatal(err)
	}
	w := &windowClient{in, out, command}
	t.Cleanup(func() {
		if command.ProcessState == nil {
			in.Close()
			if err := command.Wait(); err != nil {
				t.Error(err)
			}
		}
	})
	header := []byte{'O'}
	for _, field := range []uint32{x, y, width, height, 3} {
		header = binary.LittleEndian.AppendUint32(header, field)
	}
	w.send(t, append(header, "EYG"...))
	return w
}

func (w *windowClient) send(t *testing.T, request []byte) {
	t.Helper()
	if _, err := w.in.Write(request); err != nil {
		t.Fatal(err)
	}
	var status [1]byte
	if _, err := io.ReadFull(w.out, status[:]); err != nil || status[0] != 0 {
		t.Fatalf("window command %c failed: %v (%d)", request[0], err, status[0])
	}
}

func (w *windowClient) event(t *testing.T, expected windowEvent) {
	t.Helper()
	w.send(t, []byte{'E'})
	var actual windowEvent
	if err := binary.Read(w.out, binary.LittleEndian, &actual); err != nil || actual != expected {
		t.Fatalf("got %v, wanted %v (%v)", actual, expected, err)
	}
}

func pixel(t *testing.T, display *helper, x, y int) uint32 {
	t.Helper()
	data := display.request(t, "capture", "png 1280 720 ")
	raw, err := base64.StdEncoding.DecodeString(data)
	if err != nil {
		t.Fatal(err)
	}
	img, err := png.Decode(bytes.NewReader(raw))
	if err != nil {
		t.Fatal(err)
	}
	r, g, b, _ := img.At(x, y).RGBA()
	return r>>8<<16 | g>>8<<8 | b>>8
}

func TestWindowPixelsAndEvents(t *testing.T) {
	display := start(t, "virtual capture input")
	left := windowHelper(t, display, 100, 100, 400, 320)
	// Larger than one X11 request. Check a pixel in the final tile.
	frame := bytes.Repeat([]byte{0x12, 0x34, 0xab, 0xff}, 400*320)
	left.send(t, append([]byte{'P'}, frame...))
	if got := pixel(t, display, 499, 419); got != 0x1234ab {
		t.Fatalf("wrong pixel %06x", got)
	}

	right := windowHelper(t, display, 350, 100, 300, 320)
	if got := pixel(t, display, 499, 419); got != 0 {
		t.Fatalf("new window did not cover the first: %06x", got)
	}
	for _, item := range []struct {
		window *windowClient
		click  string
		key    byte
	}{
		{left, "click 120 150", 'a'},
		{right, "click 370 150", 'b'},
	} {
		display.request(t, item.click, "ok")
		item.window.event(t, windowEvent{2, 20, 50, 0})
		item.window.event(t, windowEvent{1, 20, 50, 1})
		display.request(t, "type "+string(item.key), "ok")
		item.window.event(t, windowEvent{3, 0, 0, uint32(item.key)})
	}
	// A covered app cannot observe events sent to the top window.
	right.send(t, []byte{'C'})
	if err := right.process.Wait(); err != nil {
		t.Fatal(err)
	}
	if got := pixel(t, display, 499, 419); got != 0x1234ab {
		t.Fatalf("exposure lost the previous frame: %06x", got)
	}
	display.request(t, "click 115 133", "ok")
	left.event(t, windowEvent{2, 15, 33, 0})
	left.event(t, windowEvent{1, 15, 33, 1})
}

func TestWindowEOFWhileWaitingForEvent(t *testing.T) {
	display := start(t, "virtual")
	w := windowHelper(t, display, 50, 100, 20, 20)
	if _, err := w.in.Write([]byte{'E'}); err != nil {
		t.Fatal(err)
	}
	w.in.Close()
	if err := w.process.Wait(); err != nil {
		t.Fatal(err)
	}
}

func TestWindowCannotCaptureOrInjectInput(t *testing.T) {
	display := start(t, "virtual capture input")
	for _, request := range []string{"capture\n", "type secret\n"} {
		w := windowHelper(t, display, 50, 100, 20, 20)
		if _, err := io.WriteString(w.in, request); err != nil {
			t.Fatal(err)
		}
		var status [1]byte
		if _, err := io.ReadFull(w.out, status[:]); err != nil || status[0] == 0 {
			t.Fatalf("expected refusal of %q: %v", request, err)
		}
		if err := w.process.Wait(); err == nil {
			t.Fatalf("window accepted forbidden request %q", request)
		}
	}
}
