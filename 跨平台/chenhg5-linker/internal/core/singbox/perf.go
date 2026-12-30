package singbox

import (
	"context"
	"time"

	"github.com/miekg/dns"
	"github.com/sagernet/sing-box/dns/transport/local"

	"github.com/chenhg5/linker/internal/core"
)

var _ core.PerfSampler = (*Core)(nil)

// Perf is the core's sampler of its process (core.PerfRecorder): it runs
// while a box does. The iOS tunnel saves and loads it (linkerkit).
func (c *Core) Perf() *core.PerfRecorder {
	c.perfOnce.Do(c.initPerf)
	return c.perf
}

func (c *Core) dnsTimer() *core.DNSTimer {
	c.perfOnce.Do(c.initPerf)
	return c.dnsTimes
}

func (c *Core) initPerf() {
	c.dnsTimes = &core.DNSTimer{}
	c.perf = core.NewPerfRecorder(core.PerfSource{
		Connections: func() int {
			n, _ := c.ConnectionCount()
			return n
		},
		Totals: func() (int64, int64) {
			up, down, _ := c.Totals()
			return up, down
		},
		DNS: c.dnsTimes,
	})
}

// syncPerf samples while a box runs. It runs with c.mu free: a sample
// asks the core for its connections.
func (c *Core) syncPerf() {
	if _, err := c.running(); err == nil {
		c.Perf().Resume()
	} else {
		c.Perf().Pause()
	}
}

// PerfSamples implements core.PerfSampler.
func (c *Core) PerfSamples() (core.PerfSamples, error) { return c.Perf().Samples(), nil }

// timedLocal is sing-box's own "local" DNS server (the system resolver,
// as on iOS) with its lookups timed for the samples. It embeds the
// concrete type, so the optional interfaces sing-box looks for on it
// (preferred domains, environment) stay as they are.
type timedLocal struct {
	*local.Transport
	timer *core.DNSTimer
}

func (t *timedLocal) Exchange(ctx context.Context, q *dns.Msg) (*dns.Msg, error) {
	start := time.Now()
	r, err := t.Transport.Exchange(ctx, q)
	t.timer.Record(time.Since(start))
	return r, err
}

func (t *timedLocal) ExchangeAsync(ctx context.Context, q *dns.Msg, callback func(*dns.Msg, error)) {
	start := time.Now()
	t.Transport.ExchangeAsync(ctx, q, func(r *dns.Msg, err error) {
		t.timer.Record(time.Since(start))
		callback(r, err)
	})
}
