// One process per WASI window. The runner passes pixels and receives events
// through a private pipe. Guests never receive X11 credentials or identifiers.
package main

import (
	"encoding/binary"
	"errors"
	"io"
	"os"
	"time"
	"unicode/utf8"

	"github.com/jezek/xgb"
	"github.com/jezek/xgb/xproto"
)

type surface struct {
	conn                    *xgb.Conn
	win                     xproto.Window
	pixels                  xproto.Pixmap
	gc                      xproto.Gcontext
	width, height           int
	protocols, deleteWindow xproto.Atom
}

var errWindow = errors.New("invalid window request")

// O + little endian x,y,w,h,title length + UTF-8 title. No other operation
// may choose a window, access the root, or submit an X11 request.
func openWindow(c *xgb.Conn, in io.Reader) (*surface, error) {
	var header struct {
		Op                          byte
		X, Y, Width, Height, Length uint32
	}
	if err := binary.Read(in, binary.LittleEndian, &header); err != nil {
		return nil, err
	}
	setup := xproto.Setup(c)
	root := setup.DefaultScreen(c)
	x, y, w, h := header.X, header.Y, header.Width, header.Height
	if header.Op != 'O' || header.Length > 128 || w == 0 || h == 0 || w > 1280 || h > 720 ||
		x > 32767 || y > 32767 || x+w > uint32(root.WidthInPixels) || y+h > uint32(root.HeightInPixels) {
		return nil, errWindow
	}
	if setup.ImageByteOrder != xproto.ImageOrderLSBFirst || root.RootDepth != 24 {
		return nil, errFormat
	}
	title := make([]byte, header.Length)
	if _, err := io.ReadFull(in, title); err != nil || !utf8.Valid(title) {
		return nil, errWindow
	}
	win, err := xproto.NewWindowId(c)
	if err != nil {
		return nil, err
	}
	mask := uint32(xproto.EventMaskButtonPress | xproto.EventMaskKeyPress | xproto.EventMaskPointerMotion | xproto.EventMaskStructureNotify | xproto.EventMaskFocusChange)
	if err := xproto.CreateWindowChecked(c, root.RootDepth, win, root.Root, int16(x), int16(y),
		uint16(w), uint16(h), 0, xproto.WindowClassInputOutput, root.RootVisual,
		xproto.CwBackPixel|xproto.CwEventMask, []uint32{0, mask}).Check(); err != nil {
		return nil, err
	}
	if err := xproto.ChangePropertyChecked(c, xproto.PropModeReplace, win, xproto.AtomWmName,
		xproto.AtomString, 8, header.Length, title).Check(); err != nil {
		return nil, err
	}
	protocols, err := xproto.InternAtom(c, false, 12, "WM_PROTOCOLS").Reply()
	if err != nil {
		return nil, err
	}
	deleteWindow, err := xproto.InternAtom(c, false, 16, "WM_DELETE_WINDOW").Reply()
	if err != nil {
		return nil, err
	}
	data := binary.LittleEndian.AppendUint32(nil, uint32(deleteWindow.Atom))
	if err := xproto.ChangePropertyChecked(c, xproto.PropModeReplace, win, protocols.Atom,
		xproto.AtomAtom, 32, 1, data).Check(); err != nil {
		return nil, err
	}

	// Make the framebuffer the window background. X11 restores it automatically
	// when another window moves away, even while the guest awaits an event.
	pixels, err := xproto.NewPixmapId(c)
	if err != nil {
		return nil, err
	}
	if err := xproto.CreatePixmapChecked(c, 24, pixels, xproto.Drawable(win), uint16(w), uint16(h)).Check(); err != nil {
		return nil, err
	}
	gc, err := xproto.NewGcontextId(c)
	if err != nil {
		return nil, err
	}
	if err := xproto.CreateGCChecked(c, gc, xproto.Drawable(win), 0, nil).Check(); err != nil {
		return nil, err
	}
	if err := xproto.MapWindowChecked(c, win).Check(); err != nil {
		return nil, err
	}
	return &surface{c, win, pixels, gc, int(w), int(h), protocols.Atom, deleteWindow.Atom}, nil
}

func (s *surface) present(rgba []byte) error {
	for i := 0; i < len(rgba); i += 4 {
		rgba[i], rgba[i+2], rgba[i+3] = rgba[i+2], rgba[i], 0
	}
	// MaximumRequestLength counts 4-byte words. PutImage has a six-word header.
	rows := (int(xproto.Setup(s.conn).MaximumRequestLength) - 6) / s.width
	if rows <= 0 {
		return errFormat
	}
	for y := 0; y < s.height; y += rows {
		end := min(s.height, y+rows)
		chunk := rgba[y*s.width*4 : end*s.width*4]
		if err := xproto.PutImageChecked(s.conn, xproto.ImageFormatZPixmap, xproto.Drawable(s.pixels),
			s.gc, uint16(s.width), uint16(end-y), 0, int16(y), 0, 24, chunk).Check(); err != nil {
			return err
		}
	}
	if err := xproto.ChangeWindowAttributesChecked(s.conn, s.win, xproto.CwBackPixmap, []uint32{uint32(s.pixels)}).Check(); err != nil {
		return err
	}
	return xproto.ClearAreaChecked(s.conn, false, s.win, 0, 0, 0, 0).Check()
}

// Event fields are kind, window-local x, y, and button or X11 keysym.
// Never return root coordinates, key events for another window, or drag
// positions outside the surface during X's implicit pointer grab.
type windowEvent [4]uint32

func (s *surface) events(queue chan<- windowEvent) {
	defer close(queue)
	setup := xproto.Setup(s.conn)
	keys, err := xproto.GetKeyboardMapping(s.conn, setup.MinKeycode, byte(setup.MaxKeycode-setup.MinKeycode+1)).Reply()
	if err != nil || keys.KeysymsPerKeycode == 0 {
		return
	}
	// PointerRoot focus on a bare display dispatches keys on hover. Require
	// activation by a click before accepting keyboard input.
	active := false
	for {
		raw, err := s.conn.WaitForEvent()
		if err != nil || raw == nil {
			return
		}
		var event windowEvent
		switch e := raw.(type) {
		case xproto.ButtonPressEvent:
			if e.Event == s.win {
				active = true
				event = windowEvent{1, uint32(e.EventX), uint32(e.EventY), uint32(e.Detail)}
			}
		case xproto.MotionNotifyEvent:
			if e.Event == s.win && len(queue) < cap(queue)/2 {
				event = windowEvent{2, uint32(e.EventX), uint32(e.EventY), 0}
			}
		case xproto.FocusOutEvent:
			if e.Event == s.win {
				active = false
			}
		case xproto.KeyPressEvent:
			if !active || e.Event != s.win || e.Detail < setup.MinKeycode || e.Detail > setup.MaxKeycode {
				continue
			}
			offset := int(e.Detail-setup.MinKeycode) * int(keys.KeysymsPerKeycode)
			key := keys.Keysyms[offset]
			if e.State&xproto.ModMaskShift != 0 && keys.KeysymsPerKeycode > 1 && keys.Keysyms[offset+1] != 0 {
				key = keys.Keysyms[offset+1]
			}
			event = windowEvent{3, 0, 0, uint32(key)}
		case xproto.ClientMessageEvent:
			if e.Window == s.win && e.Type == s.protocols && e.Format == 32 && e.Data.Data32[0] == uint32(s.deleteWindow) {
				return
			}
		case xproto.DestroyNotifyEvent:
			return
		}
		if event[0] != 0 && event[1] < uint32(s.width) && event[2] < uint32(s.height) {
			select {
			case queue <- event:
			default: // A stalled guest must not block X11 or grow an unbounded queue.
			}
		}
	}
}

type windowRequest struct {
	op     byte
	pixels []byte
}

// Read ahead so EOF cancels a blocked next_event, including on runner death.
func readWindow(in io.Reader, size int, requests chan<- windowRequest) {
	defer close(requests)
	var op [1]byte
	for {
		if _, err := io.ReadFull(in, op[:]); err != nil {
			return
		}
		request := windowRequest{op: op[0]}
		if request.op == 'P' {
			request.pixels = make([]byte, size)
			if _, err := io.ReadFull(in, request.pixels); err != nil {
				return
			}
		}
		requests <- request
	}
}

func serveWindow(in io.Reader, out io.Writer) error {
	name := os.Getenv("DISPLAY")
	if !localDisplay.MatchString(name) {
		return errWindow
	}
	conn, err := xgb.NewConnDisplay(name)
	if err != nil {
		return err
	}
	defer conn.Close()
	s, err := openWindow(conn, in)
	if err != nil {
		return err
	}
	events := make(chan windowEvent, 64)
	go s.events(events)
	requests := make(chan windowRequest)
	go readWindow(in, 4*s.width*s.height, requests)
	var last time.Time
	reply := []byte{0}
	for {
		if _, err := out.Write(reply); err != nil {
			return err
		}
		reply = reply[:1]
		command, ok := <-requests
		if !ok {
			return nil
		}
		switch command.op {
		case 'P':
			time.Sleep(time.Second/60 - time.Since(last))
			last = time.Now()
			if err := s.present(command.pixels); err != nil {
				return err
			}
		case 'E':
			select {
			case event, ok := <-events:
				if !ok {
					event = windowEvent{4}
				}
				for _, field := range event {
					reply = binary.LittleEndian.AppendUint32(reply, field)
				}
			case _, open := <-requests:
				if open {
					return errWindow
				}
				return nil
			}
		case 'C':
			_, err := out.Write(reply)
			return err
		default:
			return errWindow
		}
	}
}
