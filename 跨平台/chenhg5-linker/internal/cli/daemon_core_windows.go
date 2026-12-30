//go:build windows

package cli

import (
	"context"
	"errors"
	"github.com/chenhg5/linker/internal/helperrev"
	"net/netip"
	"time"

	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/core/dual"
	"github.com/chenhg5/linker/internal/elevation"
	"github.com/chenhg5/linker/internal/version"
)

// inProcessRemote is the "privileged" core on Windows: it runs in the same
// elevated app process, so TUN needs no Helper service. Ping always answers;
// the version is this Linker's, which is what daemon.helperState compares.
type inProcessRemote struct{ core.Core }

// Every optional interface dual.Core asks the core in use for: one that
// is missing here is missing in enhanced mode on Windows (#315: service
// checks failed at once, "this core cannot check services").
var (
	_ core.Stats             = inProcessRemote{}
	_ core.History           = inProcessRemote{}
	_ core.Fetcher           = inProcessRemote{}
	_ core.Downloader        = inProcessRemote{}
	_ core.Prober            = inProcessRemote{}
	_ core.GroupProber       = inProcessRemote{}
	_ core.DNSResolver       = inProcessRemote{}
	_ core.DirectLookup      = inProcessRemote{}
	_ core.DNSHealthReporter = inProcessRemote{}
	_ core.URLTestHistory    = inProcessRemote{}
	_ core.ConnCounter       = inProcessRemote{}
	_ core.PerfSampler       = inProcessRemote{}
	_ core.PathChecker       = inProcessRemote{}
	_ core.LogSource         = inProcessRemote{}
	_ core.LogLeveler        = inProcessRemote{}
)

func (r inProcessRemote) PerfSamples() (core.PerfSamples, error) {
	if p, ok := r.Core.(core.PerfSampler); ok {
		return p.PerfSamples()
	}
	return core.PerfSamples{}, errors.New("core records no samples")
}

func (r inProcessRemote) CheckPath(ctx context.Context, req core.PathCheck) (core.PathTiming, error) {
	if p, ok := r.Core.(core.PathChecker); ok {
		return p.CheckPath(ctx, req)
	}
	return core.PathTiming{}, errors.New("core cannot check paths")
}

// SetLogSink hands the core's log lines straight on: without it Linker's
// log had none of them in enhanced mode, warnings included.
func (r inProcessRemote) SetLogSink(fn func(core.LogLine)) {
	if s, ok := r.Core.(core.LogSource); ok {
		s.SetLogSink(fn)
	}
}

func (r inProcessRemote) SetLogLevel(level string) {
	if l, ok := r.Core.(core.LogLeveler); ok {
		l.SetLogLevel(level)
	}
}

func (r inProcessRemote) Ping(context.Context) error { return nil }

// LinkerVersion and HelperRevision are this process's: the core runs here,
// so helperState never sees it "outdated".
func (r inProcessRemote) LinkerVersion() string { return version.Version }

func (r inProcessRemote) HelperRevision() string { return helperrev.Revision }

func (r inProcessRemote) HelperFeatures() []string { return core.HelperFeatures }

// The optional interfaces the daemon and the app use (traffic, requests,
// exit-IP probes, speed tests) are forwarded to the real core; embedding
// core.Core alone would hide them.
func (r inProcessRemote) Totals() (int64, int64, error) {
	if s, ok := r.Core.(core.Stats); ok {
		return s.Totals()
	}
	return 0, 0, core.ErrNotRunning
}

func (r inProcessRemote) Connections() ([]core.Connection, error) {
	if s, ok := r.Core.(core.Stats); ok {
		return s.Connections()
	}
	return nil, core.ErrNotRunning
}

func (r inProcessRemote) CloseConnection(id string) error {
	if s, ok := r.Core.(core.Stats); ok {
		return s.CloseConnection(id)
	}
	return core.ErrNotRunning
}

func (r inProcessRemote) ClosedConnections(since uint64) ([]core.Connection, uint64, error) {
	if h, ok := r.Core.(core.History); ok {
		return h.ClosedConnections(since)
	}
	return nil, since, core.ErrNotRunning
}

func (r inProcessRemote) Fetch(ctx context.Context, outbound, url string) ([]byte, error) {
	if f, ok := r.Core.(core.Fetcher); ok {
		return f.Fetch(ctx, outbound, url)
	}
	return nil, core.ErrNotRunning
}

func (r inProcessRemote) Download(ctx context.Context, outbound, url string, max int64) (int64, time.Duration, error) {
	if d, ok := r.Core.(core.Downloader); ok {
		return d.Download(ctx, outbound, url, max)
	}
	return 0, 0, core.ErrNotRunning
}

func (r inProcessRemote) Probe(ctx context.Context, outbound string, req core.ProbeRequest) (core.ProbeResponse, error) {
	if p, ok := r.Core.(core.Prober); ok {
		return p.Probe(ctx, outbound, req)
	}
	return core.ProbeResponse{}, errors.New("this core cannot check services")
}

func (r inProcessRemote) ProbeGroup(ctx context.Context, group, dest string, dryRun bool) (core.GroupProbe, error) {
	if p, ok := r.Core.(core.GroupProber); ok {
		return p.ProbeGroup(ctx, group, dest, dryRun)
	}
	return core.GroupProbe{}, errors.New("this core cannot probe groups")
}

func (r inProcessRemote) QueryDNS(ctx context.Context, name, qtype string) (*core.DNSResponse, error) {
	if d, ok := r.Core.(core.DNSResolver); ok {
		return d.QueryDNS(ctx, name, qtype)
	}
	return nil, errors.New("this core cannot answer DNS queries")
}

func (r inProcessRemote) LookupDirect(ctx context.Context, name string) ([]netip.Addr, error) {
	if d, ok := r.Core.(core.DirectLookup); ok {
		return d.LookupDirect(ctx, name)
	}
	return nil, errors.New("this core cannot look names up directly")
}

func (r inProcessRemote) DNSHealth() (core.DNSHealth, error) {
	if d, ok := r.Core.(core.DNSHealthReporter); ok {
		return d.DNSHealth()
	}
	return core.DNSHealth{}, nil
}

func (r inProcessRemote) URLTestAlive(tag string) (alive, known bool) {
	if h, ok := r.Core.(core.URLTestHistory); ok {
		return h.URLTestAlive(tag)
	}
	return false, false
}

func (r inProcessRemote) ConnectionCount() (int, error) {
	if c, ok := r.Core.(core.ConnCounter); ok {
		return c.ConnectionCount()
	}
	list, err := r.Connections()
	return len(list), err
}

// platformRemoteFor is separated from the token check so tests can cover
// both sides of it.
func platformRemoteFor(elevated bool) dual.Remote {
	if !elevated || NewCore == nil {
		return nil
	}
	return inProcessRemote{Core: NewCore()}
}

// platformRemote: only an elevated process can create the TUN interface; an
// ordinary launch reports the helper as missing, which makes the app ask for
// a restart as administrator instead of prompting at login.
func platformRemote(_ core.Core, _ string) dual.Remote {
	return platformRemoteFor(elevation.IsElevated())
}
