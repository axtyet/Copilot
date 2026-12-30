//go:build windows

package cli

import (
	"context"
	"github.com/chenhg5/linker/internal/helperrev"
	"strings"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/core/dual"
)

type fakeCore struct{}

func (fakeCore) Name() string                       { return "fake" }
func (fakeCore) Version() string                    { return "1" }
func (fakeCore) Check([]byte) error                 { return nil }
func (fakeCore) Start([]byte) error                 { return nil }
func (fakeCore) Stop() error                        { return nil }
func (fakeCore) Running() bool                      { return false }
func (fakeCore) Groups() ([]core.GroupState, error) { return nil, nil }
func (fakeCore) Select(string, string) error        { return nil }
func (fakeCore) Test(context.Context, []string, string, time.Duration) ([]core.Delay, error) {
	return nil, nil
}

func TestPlatformRemoteElevation(t *testing.T) {
	old := NewCore
	defer func() { NewCore = old }()
	NewCore = func() core.Core { return fakeCore{} }

	if r := platformRemoteFor(false); r != nil {
		t.Fatalf("an ordinary launch got a privileged core: %T", r)
	}
	r := platformRemoteFor(true)
	if r == nil {
		t.Fatal("an elevated launch has no privileged core")
	}
	if err := r.Ping(context.Background()); err != nil {
		t.Fatalf("in-process core does not answer: %v", err)
	}
	v, ok := r.(interface{ HelperRevision() string })
	if !ok {
		t.Fatal("in-process core reports no Helper revision")
	}
	if v.HelperRevision() != helperrev.Revision {
		t.Fatalf("helper revision = %q, want %q", v.HelperRevision(), helperrev.Revision)
	}
	d := dual.New(fakeCore{}, r)
	if got := d.HelperRevision(); got != helperrev.Revision {
		t.Fatalf("dual helper revision = %q; helperState would report outdated", got)
	}
	if !d.HelperReady(context.Background()) {
		t.Fatal("dual does not see the elevated core as ready")
	}

	NewCore = nil
	if r := platformRemoteFor(true); r != nil {
		t.Fatalf("elevated launch without a constructor got %T", r)
	}
}

// probingCore can do what the daemon asks of the core in use beyond
// core.Core.
type probingCore struct {
	fakeCore
	asked []string
}

func (c *probingCore) Probe(_ context.Context, outbound string, req core.ProbeRequest) (core.ProbeResponse, error) {
	c.asked = append(c.asked, "probe "+outbound)
	return core.ProbeResponse{Status: 200}, nil
}

func (c *probingCore) ProbeGroup(_ context.Context, group, dest string, _ bool) (core.GroupProbe, error) {
	c.asked = append(c.asked, "group "+group)
	return core.GroupProbe{Group: group, Dest: dest}, nil
}

func (c *probingCore) QueryDNS(_ context.Context, name, _ string) (*core.DNSResponse, error) {
	c.asked = append(c.asked, "dns "+name)
	return &core.DNSResponse{Rcode: "NOERROR"}, nil
}

func (c *probingCore) URLTestAlive(tag string) (bool, bool) {
	c.asked = append(c.asked, "alive "+tag)
	return true, true
}

// #315: in enhanced mode on Windows (the app elevated, the core in this
// process) every service check failed at once with "this core cannot
// check services": the in-process core hid core.Prober, and with it the
// group probe, DNS queries and url-test history. dual.Core reaches them
// all now.
func TestElevatedCorePassesOptionalInterfaces(t *testing.T) {
	old := NewCore
	defer func() { NewCore = old }()
	pc := &probingCore{}
	NewCore = func() core.Core { return pc }
	d := dual.New(fakeCore{}, platformRemoteFor(true))
	if err := d.UseRemote(true); err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	if r, err := d.Probe(ctx, "TW home", core.ProbeRequest{Method: "GET", URL: "https://chatgpt.com/"}); err != nil || r.Status != 200 {
		t.Fatalf("service check in enhanced mode: %+v %v", r, err)
	}
	if _, err := d.ProbeGroup(ctx, "Smart", "example.com", true); err != nil {
		t.Fatalf("group probe in enhanced mode: %v", err)
	}
	if _, err := d.QueryDNS(ctx, "example.com", "A"); err != nil {
		t.Fatalf("DNS query in enhanced mode: %v", err)
	}
	if alive, known := d.URLTestAlive("HK"); !alive || !known {
		t.Fatal("url-test history in enhanced mode")
	}
	want := "probe TW home,group Smart,dns example.com,alive HK"
	if got := strings.Join(pc.asked, ","); got != want {
		t.Fatalf("the core was asked %q, want %q", got, want)
	}
}

type loggingCore struct {
	fakeCore
	sink  func(core.LogLine)
	level string
}

func (c *loggingCore) SetLogSink(fn func(core.LogLine)) { c.sink = fn }
func (c *loggingCore) SetLogLevel(level string)         { c.level = level }

// The elevated core's log lines reach the daemon's sink, at its level.
func TestElevatedCorePassesItsLogOn(t *testing.T) {
	old := NewCore
	defer func() { NewCore = old }()
	lc := &loggingCore{}
	NewCore = func() core.Core { return lc }
	d := dual.New(fakeCore{}, platformRemoteFor(true))
	var got []string
	d.SetLogLevel("warn")
	d.SetLogSink(func(l core.LogLine) { got = append(got, l.Text) })
	if lc.sink == nil {
		t.Fatal("the elevated core has no log sink")
	}
	lc.sink(core.LogLine{Level: "warn", Text: "a warning"})
	if len(got) != 1 || got[0] != "a warning" || lc.level != "warn" {
		t.Fatalf("got %v at level %q", got, lc.level)
	}
}
