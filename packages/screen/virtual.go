package main

import (
	"bufio"
	"context"
	"crypto/rand"
	"encoding/binary"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
	"time"
)

type virtualDisplay struct {
	display, auth string
	cmd           *exec.Cmd
}

// A private Xauthority file with one MIT-MAGIC-COOKIE-1 record. An empty
// display number permits Xvfb to allocate it atomically using -displayfd.
func authorize(path string) error {
	cookie := make([]byte, 16)
	if _, err := rand.Read(cookie); err != nil {
		return err
	}
	host, err := os.Hostname()
	if err != nil {
		return err
	}
	record := binary.BigEndian.AppendUint16(nil, 256) // FamilyLocal
	for _, field := range [][]byte{[]byte(host), nil, []byte("MIT-MAGIC-COOKIE-1"), cookie} {
		record = binary.BigEndian.AppendUint16(record, uint16(len(field)))
		record = append(record, field...)
	}
	file, err := os.OpenFile(path, os.O_CREATE|os.O_WRONLY|os.O_EXCL, 0600)
	if err != nil {
		return err
	}
	_, err = file.Write(record)
	closeErr := file.Close()
	if err != nil || closeErr != nil {
		os.Remove(path)
	}
	return errors.Join(err, closeErr)
}

func startVirtual(ctx context.Context) (*virtualDisplay, error) {
	r, w, err := os.Pipe()
	if err != nil {
		return nil, errors.New("cannot open Xvfb readiness pipe")
	}
	defer r.Close()
	defer w.Close()
	auth, err := filepath.Abs("Xauthority")
	if err != nil || authorize(auth) != nil {
		return nil, errors.New("cannot create private Xauthority")
	}
	cmd := exec.CommandContext(ctx, "Xvfb", "-displayfd", "3", "-auth", auth,
		"-nolisten", "tcp", "-noreset", "-screen", "0", "1280x720x24")
	cmd.ExtraFiles = []*os.File{w}
	cmd.SysProcAttr = &syscall.SysProcAttr{Pdeathsig: syscall.SIGTERM}
	cmd.Cancel = func() error { return cmd.Process.Signal(syscall.SIGTERM) }
	cmd.WaitDelay = 2 * time.Second
	if err := cmd.Start(); err != nil {
		os.Remove(auth)
		return nil, errors.New("cannot start Xvfb")
	}
	w.Close()
	r.SetReadDeadline(time.Now().Add(8 * time.Second))
	reader := bufio.NewScanner(r)
	if !reader.Scan() || !localDisplay.MatchString(":"+reader.Text()) {
		server := virtualDisplay{auth: auth, cmd: cmd}
		server.close()
		return nil, errors.New("Xvfb did not start")
	}
	return &virtualDisplay{":" + reader.Text(), auth, cmd}, nil
}

func (v *virtualDisplay) close() {
	v.cmd.Process.Signal(syscall.SIGTERM)
	v.cmd.Wait()
	os.Remove(v.auth)
}
