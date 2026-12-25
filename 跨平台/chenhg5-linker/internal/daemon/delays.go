package daemon

import (
	"encoding/json"
	"net/url"
	"os"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/core"
)

// delayTTL is how long a latency measurement counts as current: the menu
// bar, line-failure alerts and GET /v1/delays without max_age use only
// measurements this young. Older ones are kept (delays.json) for pages that
// show when each line was last tested.
const delayTTL = 10 * time.Minute

// delayMax is how many nodes and groups delays.json keeps; past it the
// oldest measurements go.
const delayMax = 2000

// delayCache remembers the last latency test of each node or group (from
// Service.Test) and keeps it in delays.json under the home directory, so
// it outlives a restart. Tests run concurrently: guarded by mu.
type delayCache struct {
	mu   sync.Mutex
	path string
	last map[string]api.NodeDelay
}

type delayFile struct {
	Version int                      `json:"version"`
	Delays  map[string]api.NodeDelay `json:"delays"`
}

// load reads delays.json at path; a missing or unreadable file starts empty.
func (c *delayCache) load(path string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	c.path, c.last = path, map[string]api.NodeDelay{}
	b, err := os.ReadFile(path)
	if err != nil {
		return
	}
	var f delayFile
	if json.Unmarshal(b, &f) == nil && f.Delays != nil {
		c.last = f.Delays
		c.trimLocked()
	}
}

// record keeps ds, measured at at. known, when not nil, is every node and
// group that exists now: results for others (removed from the profile or
// a subscription) are dropped; what was just measured always stays.
func (c *delayCache) record(ds []core.Delay, at time.Time, known map[string]bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.last == nil {
		c.last = map[string]api.NodeDelay{}
	}
	for _, d := range ds {
		c.last[d.Name] = api.NodeDelay{MS: d.MS, Error: d.Error, ErrorCode: d.ErrorCode, At: at}
	}
	if known != nil {
		measured := map[string]bool{}
		for _, d := range ds {
			measured[d.Name] = true
		}
		for n := range c.last {
			if !known[n] && !measured[n] {
				delete(c.last, n)
			}
		}
	}
	c.trimLocked()
	c.saveLocked()
}

// trimLocked drops the oldest measurements beyond delayMax.
func (c *delayCache) trimLocked() {
	if len(c.last) <= delayMax {
		return
	}
	names := make([]string, 0, len(c.last))
	for n := range c.last {
		names = append(names, n)
	}
	sort.Slice(names, func(i, j int) bool {
		a, b := c.last[names[i]].At, c.last[names[j]].At
		if !a.Equal(b) {
			return a.After(b)
		}
		return names[i] < names[j]
	})
	for _, n := range names[delayMax:] {
		delete(c.last, n)
	}
}

func (c *delayCache) saveLocked() {
	if c.path == "" {
		return
	}
	b, err := json.Marshal(delayFile{Version: 1, Delays: c.last})
	if err != nil {
		return
	}
	tmp := c.path + ".tmp"
	if os.WriteFile(tmp, b, 0o600) == nil {
		_ = os.Rename(tmp, c.path)
	}
}

// within returns the measurements no older than maxAge at now; 0 means all.
func (c *delayCache) within(now time.Time, maxAge time.Duration) map[string]api.NodeDelay {
	c.mu.Lock()
	defer c.mu.Unlock()
	out := map[string]api.NodeDelay{}
	for n, d := range c.last {
		if maxAge > 0 && now.Sub(d.At) > maxAge {
			continue
		}
		out[n] = d
	}
	return out
}

// fresh returns the measurements younger than delayTTL at now.
func (c *delayCache) fresh(now time.Time) map[string]api.NodeDelay {
	return c.within(now, delayTTL)
}

// delayReason says what kind of failure a latency test error is, from
// the message the core gives (Go's and sing-box's error texts; the helper
// passes them on as text).
func delayReason(msg string) string {
	m := strings.ToLower(msg)
	has := func(subs ...string) bool {
		for _, s := range subs {
			if strings.Contains(m, s) {
				return true
			}
		}
		return false
	}
	switch {
	case has("no such host", "lookup ", "server misbehaving"):
		return api.ReasonDelayDNS // also a lookup that timed out
	case has("deadline exceeded", "timeout", "timed out"):
		return api.ReasonDelayTimeout
	case has("connection refused", "actively refused"):
		return api.ReasonDelayRefused
	case has("tls:", "x509", "certificate", "handshake"):
		return api.ReasonDelayTLS
	case has("eof", "connection reset", "broken pipe", "forcibly closed", "closed"):
		return api.ReasonDelayClosed
	}
	return api.ReasonDelayFailed
}

// Delays returns the latency of each node or group tested in the last ten
// minutes, by name: what the menu bar shows.
func (s *Service) Delays() api.Delays {
	return api.Delays{Delays: s.delays.fresh(time.Now())}
}

// DelaysQuery is GET /v1/delays: max_age is in seconds (default 600, the
// last ten minutes); 0 returns every measurement kept, however old.
func (s *Service) DelaysQuery(v url.Values) (api.Delays, error) {
	maxAge := delayTTL
	if a := v.Get("max_age"); a != "" {
		n, err := strconv.Atoi(a)
		if err != nil || n < 0 {
			return api.Delays{}, errorf(api.CodeBadRequest, "max_age is a number of seconds; 0 for all", "bad max_age %q", a)
		}
		maxAge = time.Duration(n) * time.Second
	}
	return api.Delays{Delays: s.delays.within(time.Now(), maxAge)}, nil
}
