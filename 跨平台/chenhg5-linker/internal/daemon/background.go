package daemon

import (
	"context"
	"log"
	"sync"
	"time"
)

// background tracks the goroutines a Service starts on its own: the loops
// Run starts and work such as locating nodes after the core starts. They
// write into the home folder (regions, state, the profile), so Shutdown
// stops them and waits before it returns: nothing writes there after.
type background struct {
	once   sync.Once
	ctx    context.Context
	cancel context.CancelFunc
	wg     sync.WaitGroup
}

func (b *background) init() {
	b.once.Do(func() { b.ctx, b.cancel = context.WithCancel(context.Background()) })
}

// backgroundWait is how long Shutdown waits for background work to stop.
const backgroundWait = 15 * time.Second

// goBackground runs f in a goroutine with a context that ends when parent
// does or when the service shuts down.
func (s *Service) goBackground(parent context.Context, f func(context.Context)) {
	s.bg.init()
	ctx, cancel := context.WithCancel(parent)
	stop := context.AfterFunc(s.bg.ctx, cancel)
	// AfterFunc runs cancel in its own goroutine, possibly after f has
	// started: work started after Shutdown must see its context ended.
	if s.bg.ctx.Err() != nil {
		cancel()
	}
	s.bg.wg.Add(1)
	go func() {
		defer s.bg.wg.Done()
		defer stop()
		defer cancel()
		f(ctx)
	}()
}

// stopBackground ends the background work and waits for it, at most
// backgroundWait. Callers must not hold s.mu: the work may need it to
// finish.
func (s *Service) stopBackground() {
	s.bg.init()
	s.bg.cancel()
	done := make(chan struct{})
	go func() { s.bg.wg.Wait(); close(done) }()
	select {
	case <-done:
	case <-time.After(backgroundWait):
		log.Printf("linkerd: background work still running after %s; shutting down anyway", backgroundWait)
	}
}
