package daemon

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// Shutdown stops the service's background work and waits for it: what it
// writes into the home folder is written before Shutdown returns, so a
// test's temporary home can be removed right after.
func TestShutdownWaitsForBackgroundWork(t *testing.T) {
	s, _, _ := newTempService(t)
	marker := filepath.Join(s.home, "late-write")
	started := make(chan struct{})
	s.goBackground(context.Background(), func(ctx context.Context) {
		close(started)
		<-ctx.Done() // until Shutdown
		time.Sleep(50 * time.Millisecond)
		_ = os.WriteFile(marker, []byte("x"), 0o600)
	})
	// Run's loops end with their own context too.
	loopCtx, cancelLoop := context.WithCancel(context.Background())
	defer cancelLoop()
	loopDone := make(chan struct{})
	s.goBackground(loopCtx, func(ctx context.Context) { <-ctx.Done(); close(loopDone) })
	<-started
	s.Shutdown()
	if _, err := os.Stat(marker); err != nil {
		t.Fatalf("Shutdown returned before the background work finished: %v", err)
	}
	select {
	case <-loopDone:
	default:
		t.Fatal("a loop was not stopped by Shutdown")
	}
	// Work started after Shutdown ends at once.
	ran := make(chan bool, 1)
	s.goBackground(context.Background(), func(ctx context.Context) { ran <- ctx.Err() != nil })
	if !<-ran {
		t.Fatal("background work after Shutdown got a live context")
	}
	s.Shutdown() // twice is fine
}
