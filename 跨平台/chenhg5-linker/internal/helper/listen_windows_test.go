package helper

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/core/remote"
	"golang.org/x/sys/windows"
)

func TestWindowsServeRequiresSID(t *testing.T) {
	dir := t.TempDir()
	err := Serve(context.Background(), Options{
		Socket: fmt.Sprintf(`\\.\pipe\linker-helper-sid-test-%d`, os.Getpid()),
		Dir:    dir, OwnerHome: dir, Core: &fakeCore{},
	})
	if err == nil || !strings.Contains(err.Error(), "SID") {
		t.Fatalf("missing Windows SID did not fail closed: %v", err)
	}
}

func TestWindowsServeRPCAndShutdown(t *testing.T) {
	u, err := windows.GetCurrentProcessToken().GetTokenUser()
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	path := fmt.Sprintf(`\\.\pipe\linker-helper-rpc-test-%d`, os.Getpid())
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	fc := &fakeCore{}
	go func() {
		done <- Serve(ctx, Options{Socket: path, Dir: filepath.Join(dir, "helper"),
			OwnerHome: dir, OwnerSID: u.User.Sid.String(), Core: fc, flush: func() {}})
	}()
	t.Cleanup(func() {
		cancel()
		select {
		case err := <-done:
			if err != nil {
				t.Error(err)
			}
		case <-time.After(5 * time.Second):
			t.Error("Windows helper did not stop")
		}
	})
	c := remote.Dial(path)
	deadline := time.Now().Add(5 * time.Second)
	for {
		ping, stop := context.WithTimeout(context.Background(), 100*time.Millisecond)
		err := c.Ping(ping)
		stop()
		if err == nil {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("Windows helper not answering: %v", err)
		}
		time.Sleep(10 * time.Millisecond)
	}
	if err := c.Start([]byte(`{"log":{"output":"C:\\Windows\\forbidden.log"}}`)); err != nil {
		t.Fatal(err)
	}
	if !c.Running() || c.Name() != "fake" {
		t.Fatal("existing remote protocol did not work over a pipe")
	}
	if err := c.Stop(); err != nil {
		t.Fatal(err)
	}
	if c.Running() {
		t.Fatal("core did not stop through remote protocol")
	}
}
