package main

import (
	"bytes"
	"encoding/base64"
	"errors"
	"fmt"
	"image"
	"image/png"

	"github.com/jezek/xgb/xproto"
	"github.com/jezek/xgb/xtest"
)

var (
	errUnavailable = errors.New("display unavailable")
	errFormat      = errors.New("unsupported display pixel format")
	errInput       = errors.New("cannot send input to display")
)

func (s screen) png() (string, error) {
	root := xproto.Drawable(s.root)
	geometry, err := xproto.GetGeometry(s.conn, root).Reply()
	if err != nil {
		return "", errUnavailable
	}
	w, h := int(geometry.Width), int(geometry.Height)
	if w*h > 4096*2160 {
		return "", errors.New("screen is too large")
	}
	// Xvfb depth 24 and common local X11 TrueColor visuals use BGRX pixels.
	setup := xproto.Setup(s.conn)
	if setup.ImageByteOrder != xproto.ImageOrderLSBFirst || geometry.Depth != 24 {
		return "", errFormat
	}
	frame, err := xproto.GetImage(s.conn, xproto.ImageFormatZPixmap, root, 0, 0,
		geometry.Width, geometry.Height, 0xffffffff).Reply()
	if err != nil {
		return "", errUnavailable
	}
	if len(frame.Data) != 4*w*h {
		return "", errFormat
	}
	for i := 0; i < len(frame.Data); i += 4 {
		frame.Data[i], frame.Data[i+2], frame.Data[i+3] = frame.Data[i+2], frame.Data[i], 255
	}
	img := &image.RGBA{Pix: frame.Data, Stride: w * 4, Rect: image.Rect(0, 0, w, h)}
	var encoded bytes.Buffer
	if err := png.Encode(&encoded, img); err != nil || encoded.Len() > 4<<20 {
		return "", errors.New("cannot encode a PNG within 4 MiB")
	}
	return fmt.Sprintf("png %d %d %s", w, h, base64.StdEncoding.EncodeToString(encoded.Bytes())), nil
}

// Without a window manager Xvfb starts with pointer-root focus. Give the
// topmost mapped application focus before sending keys, but never change
// focus on a local desktop or override an application's existing choice.
func (s screen) focus() error {
	if !s.virtual {
		return nil
	}
	focus, err := xproto.GetInputFocus(s.conn).Reply()
	if err != nil {
		return errUnavailable
	}
	if focus.Focus > xproto.InputFocusPointerRoot && focus.Focus != s.root {
		return nil
	}
	tree, err := xproto.QueryTree(s.conn, s.root).Reply()
	if err != nil {
		return errUnavailable
	}
	for i := len(tree.Children) - 1; i >= 0; i-- {
		win := tree.Children[i]
		info, err := xproto.GetWindowAttributes(s.conn, win).Reply()
		if err == nil && info.MapState == xproto.MapStateViewable && info.Class == xproto.WindowClassInputOutput && !info.OverrideRedirect {
			if xproto.SetInputFocusChecked(s.conn, xproto.InputFocusPointerRoot, win, xproto.TimeCurrentTime).Check() == nil {
				return nil
			}
		}
	}
	return errors.New("no window is available for keyboard input")
}

func (s screen) event(kind, detail byte, x, y int16) error {
	if err := xtest.FakeInputChecked(s.conn, kind, detail, 0, s.root, x, y, 0).Check(); err != nil {
		return errInput
	}
	return nil
}

func (s screen) pointer(x, y int16, click bool) error {
	geometry, err := xproto.GetGeometry(s.conn, xproto.Drawable(s.root)).Reply()
	if err != nil {
		return errUnavailable
	}
	if uint16(x) >= geometry.Width || uint16(y) >= geometry.Height {
		return errors.New("coordinates outside the screen")
	}
	if err := s.event(xproto.MotionNotify, 0, x, y); err != nil || !click {
		return err
	}
	// Standalone Xvfb has no window manager to focus the clicked client.
	// Never interfere with the policy of a real window manager.
	root, err := xproto.GetWindowAttributes(s.conn, s.root).Reply()
	if err != nil {
		return errUnavailable
	}
	if root.AllEventMasks&xproto.EventMaskSubstructureRedirect == 0 {
		pointer, err := xproto.QueryPointer(s.conn, s.root).Reply()
		if err != nil {
			return errUnavailable
		}
		if pointer.Child != 0 {
			if err := xproto.SetInputFocusChecked(s.conn, xproto.InputFocusPointerRoot, pointer.Child, xproto.TimeCurrentTime).Check(); err != nil {
				return errInput
			}
		}
	}
	if err := s.event(xproto.ButtonPress, 1, 0, 0); err != nil {
		return err
	}
	return s.event(xproto.ButtonRelease, 1, 0, 0)
}

const shiftLeft = 0xffe1

var namedKeys = map[string]xproto.Keysym{
	"Backspace": 0xff08, "Tab": 0xff09, "Enter": 0xff0d, "Escape": 0xff1b,
	"Home": 0xff50, "Left": 0xff51, "Up": 0xff52, "Right": 0xff53,
	"Down": 0xff54, "PageUp": 0xff55, "PageDown": 0xff56, "End": 0xff57,
	"Delete": 0xffff, "Space": 0x20,
}

func keysyms(cmd, arg string) ([]xproto.Keysym, error) {
	if cmd == "press" {
		if sym, ok := namedKeys[arg]; ok {
			return []xproto.Keysym{sym}, nil
		}
		if len(arg) != 1 {
			return nil, errors.New("unknown key")
		}
	}
	if len(arg) == 0 || len(arg) > 1024 {
		return nil, errors.New("expected 1 to 1024 characters")
	}
	out := make([]xproto.Keysym, len(arg))
	for i, ch := range arg {
		if ch < 0x20 || ch > 0x7e {
			return nil, errors.New("expected printable ASCII")
		}
		out[i] = xproto.Keysym(ch)
	}
	return out, nil
}

type key struct {
	code  byte
	shift bool
}

func (s screen) keyboard(cmd, arg string) error {
	symbols, err := keysyms(cmd, arg)
	if err != nil {
		return err
	}
	setup := xproto.Setup(s.conn)
	mapping, err := xproto.GetKeyboardMapping(s.conn, setup.MinKeycode, byte(setup.MaxKeycode-setup.MinKeycode+1)).Reply()
	if err != nil || mapping.KeysymsPerKeycode == 0 {
		return errInput
	}
	// Use the server's unshifted and shifted levels. Do not alter the X
	// keymap or clipboard to synthesize unsupported characters.
	keys := make(map[xproto.Keysym]key)
	for i, sym := range mapping.Keysyms {
		level := i % int(mapping.KeysymsPerKeycode)
		if _, exists := keys[sym]; !exists && level < 2 {
			keys[sym] = key{byte(setup.MinKeycode) + byte(i/int(mapping.KeysymsPerKeycode)), level == 1}
		}
	}
	shift := keys[shiftLeft].code
	for _, sym := range symbols {
		if k := keys[sym]; k.code == 0 || (k.shift && shift == 0) {
			return errors.New("key unavailable on this display")
		}
	}
	if err := s.focus(); err != nil {
		return err
	}
	for _, sym := range symbols {
		k := keys[sym]
		if k.shift {
			if err := s.event(xproto.KeyPress, shift, 0, 0); err != nil {
				return err
			}
		}
		press := s.event(xproto.KeyPress, k.code, 0, 0)
		release := s.event(xproto.KeyRelease, k.code, 0, 0)
		if k.shift {
			if err := s.event(xproto.KeyRelease, shift, 0, 0); err != nil {
				return err
			}
		}
		if press != nil || release != nil {
			return errInput
		}
	}
	return nil
}
