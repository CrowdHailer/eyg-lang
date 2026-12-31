// eyg-screen serves one display on a private, line-oriented pipe. The host
// chooses the display and the grants before accepting any program commands.
package main

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"os/signal"
	"regexp"
	"strconv"
	"strings"
	"syscall"

	"github.com/jezek/xgb"
	"github.com/jezek/xgb/xproto"
	"github.com/jezek/xgb/xtest"
)

type grants struct {
	capture, input bool
}

func permissions(args []string) (grants, error) {
	var g grants
	for _, arg := range args {
		switch arg {
		case "capture":
			g.capture = true
		case "input":
			g.input = true
		default:
			return grants{}, errors.New("unknown screen permission")
		}
	}
	return g, nil
}

type screen struct {
	grants
	virtual bool
	conn    *xgb.Conn
	root    xproto.Window
}

// Never allow an empty display (which would select the host's default), a
// remote server, or an arbitrary Unix socket path.
var localDisplay = regexp.MustCompile(`^:[0-9]{1,5}$`)

func main() {
	// Only protocol messages can leave this process, including on X disconnect.
	xgb.Logger.SetOutput(io.Discard)
	if len(os.Args) == 2 && os.Args[1] == "window" {
		if err := serveWindow(os.Stdin, os.Stdout); err != nil {
			os.Stdout.Write([]byte{1})
			os.Exit(1)
		}
		return
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM, syscall.SIGHUP, syscall.SIGPIPE)
	defer stop()
	if err := run(ctx, os.Args[1:]); err != nil {
		fmt.Println("error", err)
		os.Exit(1)
	}
}

func run(ctx context.Context, args []string) error {
	if len(args) == 0 || (args[0] != "local" && args[0] != "virtual") {
		return errors.New("expected local or virtual")
	}
	g, err := permissions(args[1:])
	if err != nil {
		return err
	}
	virtual := args[0] == "virtual"
	name := os.Getenv("DISPLAY")
	if virtual {
		server, err := startVirtual(ctx)
		if err != nil {
			return err
		}
		defer server.close()
		name = server.display
		if err := os.Setenv("XAUTHORITY", server.auth); err != nil {
			return errors.New("cannot configure display authorization")
		}
	}
	if !localDisplay.MatchString(name) {
		return errors.New("expected an explicit local DISPLAY such as :1")
	}
	conn, err := xgb.NewConnDisplay(name)
	if err != nil {
		return errors.New("cannot open display")
	}
	defer conn.Close()
	if g.input && xtest.Init(conn) != nil {
		return errors.New("XTEST input unavailable")
	}
	s := screen{g, virtual, conn, xproto.Setup(conn).DefaultScreen(conn).Root}
	fmt.Println(name)
	// SIGTERM must clean up Xvfb even while the caller holds stdin open.
	done := make(chan error, 1)
	go func() { done <- s.serve() }()
	select {
	case <-ctx.Done():
		return nil
	case err := <-done:
		return err
	}
}

func (s screen) serve() error {
	scanner := bufio.NewScanner(os.Stdin)
	scanner.Buffer(make([]byte, 2048), 2048)
	for scanner.Scan() {
		response, err := s.command(scanner.Text())
		if err != nil {
			fmt.Println("error", err)
		} else {
			fmt.Println(response)
		}
	}
	if scanner.Err() != nil {
		return errors.New("invalid screen request")
	}
	return nil
}

func (s screen) command(line string) (string, error) {
	cmd, arg, hasArg := strings.Cut(line, " ")
	if cmd == "capture" && !hasArg {
		if !s.capture {
			return "", errors.New("screen capture permission denied")
		}
		return s.png()
	}
	if !s.input {
		return "", errors.New("screen input permission denied")
	}
	switch cmd {
	case "move", "click":
		a, b, _ := strings.Cut(arg, " ")
		x, xerr := strconv.ParseUint(a, 10, 15)
		y, yerr := strconv.ParseUint(b, 10, 15)
		if xerr != nil || yerr != nil {
			return "", errors.New("invalid pointer coordinates")
		}
		return "ok", s.pointer(int16(x), int16(y), cmd == "click")
	case "press", "type":
		return "ok", s.keyboard(cmd, arg)
	default:
		return "", errors.New("unknown screen command")
	}
}
