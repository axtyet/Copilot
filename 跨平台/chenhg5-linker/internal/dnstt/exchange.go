package dnstt

import (
	"context"
	"strings"
	"sync"
	"time"

	"www.bamsoftware.com/git/dnstt.git/turbotunnel"
)

// Exchange sends one DNS query (wire format) and returns the answer.
type Exchange func(ctx context.Context, query []byte) ([]byte, error)

const (
	// exchangeTimeout bounds one query: a lost one must not hold a sender.
	exchangeTimeout = 15 * time.Second
	// After a failed query, senders pause, from minBackoff doubling to
	// maxBackoff while queries keep failing. A resolver that limits the
	// rate (HTTP 429) gets retryAfter, dnstt's default when the server
	// gives no Retry-After.
	minBackoff = 250 * time.Millisecond
	maxBackoff = 10 * time.Second
	retryAfter = 10 * time.Second
)

// exchangeConn is a net.PacketConn that sends each packet written to it as
// a DNS query through exchange, with up to senders in flight, and gives
// the answers back to ReadFrom. It is to Exchange what dnstt-client's
// HTTPPacketConn is to DoH.
type exchangeConn struct {
	exchange Exchange
	ctx      context.Context
	cancel   context.CancelFunc

	mu        sync.Mutex
	notBefore time.Time
	backoff   time.Duration

	*turbotunnel.QueuePacketConn
}

func newExchangeConn(exchange Exchange, senders int) *exchangeConn {
	ctx, cancel := context.WithCancel(context.Background())
	c := &exchangeConn{
		exchange:        exchange,
		ctx:             ctx,
		cancel:          cancel,
		QueuePacketConn: turbotunnel.NewQueuePacketConn(turbotunnel.DummyAddr{}, 0),
	}
	for range senders {
		go c.sendLoop()
	}
	return c
}

// Close cancels the queries in flight and ends the senders.
func (c *exchangeConn) Close() error {
	c.cancel()
	return c.QueuePacketConn.Close()
}

func (c *exchangeConn) sendLoop() {
	out := c.QueuePacketConn.OutgoingQueue(turbotunnel.DummyAddr{})
	for {
		var q []byte
		select {
		case <-c.ctx.Done():
			return
		case q = <-out:
		}
		// While paused, queries are dropped, not held: KCP sends what
		// was lost again, and polls come anyway.
		if c.paused() {
			continue
		}
		ctx, cancel := context.WithTimeout(c.ctx, exchangeTimeout)
		answer, err := c.exchange(ctx, q)
		cancel()
		if c.ctx.Err() != nil {
			return
		}
		if err != nil {
			c.failed(err)
			continue
		}
		c.succeeded()
		c.QueuePacketConn.QueueIncoming(answer, turbotunnel.DummyAddr{})
	}
}

func (c *exchangeConn) paused() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return time.Now().Before(c.notBefore)
}

func (c *exchangeConn) failed(err error) {
	c.mu.Lock()
	defer c.mu.Unlock()
	wait := retryAfter
	if !rateLimited(err) {
		c.backoff = min(max(c.backoff*2, minBackoff), maxBackoff)
		wait = c.backoff
	}
	if t := time.Now().Add(wait); t.After(c.notBefore) {
		c.notBefore = t
	}
}

func (c *exchangeConn) succeeded() {
	c.mu.Lock()
	c.backoff = 0
	c.mu.Unlock()
}

// rateLimited reports whether err is a resolver asking to slow down (DoH:
// HTTP 429 Too Many Requests).
func rateLimited(err error) bool {
	s := err.Error()
	return strings.Contains(s, "429") || strings.Contains(s, "Too Many Requests")
}
