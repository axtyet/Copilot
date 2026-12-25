package daemon

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/core/dual"
	"github.com/chenhg5/linker/internal/core/remote"
	"github.com/chenhg5/linker/internal/core/singbox"
	"github.com/chenhg5/linker/internal/helper"
	"github.com/chenhg5/linker/internal/profile"
)

// TestPreviewAcceptanceDriver is an opt-in live daemon half of the Mac
// handoff test. A private marker asks it to hand off and quit; the real
// Preview app then resumes the same isolated home. It adds no production
// endpoint and never enables the system proxy or installs a Helper.
func TestPreviewAcceptanceDriver(t *testing.T) {
	home := os.Getenv("LINKER_ACCEPTANCE_HOME")
	if home == "" {
		t.Skip("explicit live Preview acceptance only")
	}
	if !strings.HasPrefix(home, filepath.Join(os.TempDir(), "linker-preview-acceptance-")) {
		t.Fatal("not an acceptance home")
	}
	p, err := profile.Load(filepath.Join(home, "profile.yaml"))
	if err != nil {
		t.Fatal(err)
	}
	if p.Listen == "" || strings.Contains(p.Listen, ":10808") {
		t.Fatal("unsafe proxy port")
	}
	s, err := New(Config{Home: home, Core: dual.New(singbox.New(), remote.Dial(helper.PathsFor(helper.PreviewLabel).Socket)), NoUpdates: "live Preview acceptance"})
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Minute)
	defer cancel()
	ready := make(chan struct{})
	done := make(chan error, 1)
	go func() { done <- Run(ctx, s, RunOptions{Addr: "127.0.0.1:9098", Ready: ready}) }()
	select {
	case <-ready:
	case err := <-done:
		t.Fatal(err)
	case <-ctx.Done():
		t.Fatal(ctx.Err())
	}
	if err := os.WriteFile(filepath.Join(home, "driver-ready"), []byte("ready"), 0600); err != nil {
		t.Fatal(err)
	}
	for {
		if _, err := os.Stat(filepath.Join(home, "request-handoff")); err == nil {
			s.handOffToHelper()
			s.mu.Lock()
			handed := s.st.HelperCore
			s.mu.Unlock()
			if !handed {
				cancel()
				<-done
				t.Fatal("handoff did not complete")
			}
			if err := os.WriteFile(filepath.Join(home, "handoff-complete"), []byte("ready"), 0600); err != nil {
				t.Fatal(err)
			}
			cancel()
			if err := <-done; err != nil {
				t.Fatal(err)
			}
			return
		}
		select {
		case <-time.After(100 * time.Millisecond):
		case <-ctx.Done():
			<-done
			t.Fatal("acceptance timed out")
		}
	}
}
