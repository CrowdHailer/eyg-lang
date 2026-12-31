package main

import (
	"bytes"
	"context"
	"fmt"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"
)

func TestBrowser(t *testing.T) {
	if os.Getenv("EYG_CHROMIUM") == "" {
		t.Skip("set EYG_CHROMIUM to run the CLI browser suite")
	}
	browser, err := filepath.Abs("../../../dark/browser")
	if err != nil {
		t.Fatal(err)
	}
	module := fmt.Sprintf("let browser = import %q\n", filepath.Join(browser, "index.eyg"))
	f := &fixture{}
	server := httptest.NewServer(f)
	defer server.Close()
	run := func(t *testing.T, args ...string) {
		t.Helper()
		dir := t.TempDir()
		ctx, cancel := context.WithTimeout(context.Background(), 120*time.Second)
		defer cancel()
		command := exec.CommandContext(ctx, "eyg", append([]string{"run"}, args...)...)
		command.Dir = dir
		command.Env = append(os.Environ(), "TMPDIR="+dir, "EYG_ORIGIN=http://127.0.0.1:1")
		var output bytes.Buffer
		command.Stdout, command.Stderr = &output, &output
		if err := runFixture(command, server.URL); err != nil {
			t.Fatalf("%v\n%s", err, output.String())
		}
		if leftovers, err := filepath.Glob(filepath.Join(dir, "eyg-*")); err != nil || len(leftovers) > 0 {
			t.Fatalf("leaked browser directory %v (%v)", leftovers, err)
		}
	}
	t.Run("commands", func(t *testing.T) {
		run(t, filepath.Join(browser, "test.eyg"))
		if !f.redirected.Load() {
			t.Error("redirect fixture was not requested")
		}
		if f.leaked.Load() {
			t.Error("private subresource or redirect reached loopback")
		}
	})
	t.Run("exit", func(t *testing.T) {
		run(t, "-c", module+`browser.run((_) -> {
		  match perform Browser(PageInfo({})) {
		    Ok(_) -> { perform Exit(0) }
		    Error(reason) -> { !never(perform Abort(reason)) }
		  }
		})`)
	})
	t.Run("lazy", func(t *testing.T) {
		run(t, "-c", module+`handle Spawn((_, _) -> { !never(perform Exit(3)) },
		  (_) -> { browser.run((_) -> { {} }) })`)
	})
}
