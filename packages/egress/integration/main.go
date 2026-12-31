// Serve the same offline fixture to either the EYG CLI or a local Cloud box.
package main

import (
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"sync/atomic"
)

type fixture struct {
	redirected atomic.Bool
	leaked     atomic.Bool
}

func (f *fixture) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	local := "http://" + r.Context().Value(http.LocalAddrContextKey).(net.Addr).String() + "/private"
	switch r.URL.Path {
	case "/private":
		f.leaked.Store(true)
		fmt.Fprintln(os.Stderr, "Browser reached a private endpoint")
		w.WriteHeader(http.StatusForbidden)
	case "/redirect":
		f.redirected.Store(true)
		http.Redirect(w, r, local, http.StatusFound)
	case "/":
		if r.RequestURI != "http://1.1.1.1/" {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "text/html")
		fmt.Fprintf(w, `<!doctype html><title>Order</title>
		  <button onclick="window.count = (window.count || 0) + 1;
		    document.querySelector('output').innerText = customer.value + ' chose ' + fruit.value">Order</button>
		  <label>Name <input id="customer"></label>
		  <select id="fruit"><option>Apple</option><option>Pear</option></select>
		  <output>Ready</output>
		  <a download="binary.dat" href="data:application/octet-stream;base64,AP8B">Save</a>
		  <input type="file" id="upload">
		  <img hidden src="/redirect"><img hidden src="%s">`, local)
	default:
		http.NotFound(w, r)
	}
}

// Chrome 159 shows an HTTPS-only interstitial before the offline HTTP
// gateway can answer. Scope the exception to the fixture's exact origin
// and lifetime. No runtime or production launch flags change.
func runFixture(cmd *exec.Cmd, gateway string) error {
	chrome, err := exec.LookPath(os.Getenv("EYG_CHROMIUM"))
	if err != nil {
		return err
	}
	dir, err := os.MkdirTemp("", "browser-fixture-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	launcher := filepath.Join(dir, "chrome")
	// Both hosts launch a single executable with a private environment.
	quoted := "'" + strings.ReplaceAll(chrome, "'", "'\\''") + "'"
	script := "#!/bin/sh\nexec " + quoted + " --unsafely-treat-insecure-origin-as-secure=http://1.1.1.1 \"$@\"\n"
	if err := os.WriteFile(launcher, []byte(script), 0700); err != nil {
		return err
	}
	cmd.Env = append(cmd.Environ(), "EYG_BROWSER_FIXTURE=1", "EYG_BROWSER_PROXY="+gateway, "EYG_CHROMIUM="+launcher)
	return cmd.Run()
}

func main() {
	f := &fixture{}
	server := httptest.NewServer(f)
	if len(os.Args) > 1 {
		cmd := exec.Command(os.Args[1], os.Args[2:]...)
		cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
		err := runFixture(cmd, server.URL)
		server.Close()
		if err != nil {
			fmt.Fprintln(os.Stderr, err)
			os.Exit(1)
		}
		if !f.redirected.Load() || f.leaked.Load() {
			fmt.Fprintln(os.Stderr, "expected a redirect attempt with no private requests")
			os.Exit(1)
		}
		return
	}
	defer server.Close()
	fmt.Println(server.URL)
	stop := make(chan os.Signal, 1)
	signal.Notify(stop, os.Interrupt)
	<-stop
}
