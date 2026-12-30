package daemon

import (
	"context"
	"encoding/json"
	"errors"
	"net/netip"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/region"
)

// pathCore answers path checks with fixed times: past Linker 40 ms,
// through it 40+added ms (www.apple.com goes on the line JP); line tests
// lineMS (0: they fail).
type pathCore struct {
	fakeCore
	added, lineMS int
	tooOld        bool
	dnsAnswer     string        // Linker's DNS answers this (none: no answer)
	dnsDelay      time.Duration // and takes this long
	calls         atomic.Int32
	wait          chan struct{}
}

func (c *pathCore) Groups() ([]core.GroupState, error) {
	return []core.GroupState{{Name: "Proxy", Type: "select", Members: []string{"JP"}, Selected: "JP", Now: "JP"}}, nil
}

func (c *pathCore) CheckPath(ctx context.Context, req core.PathCheck) (core.PathTiming, error) {
	c.calls.Add(1)
	if c.wait != nil {
		<-c.wait
	}
	if c.tooOld {
		return core.PathTiming{}, core.ErrTooOld
	}
	if err := core.ValidatePathCheck(req); err != nil {
		return core.PathTiming{}, err
	}
	if !req.Through {
		return core.PathTiming{DNSMS: 5, ConnectMS: 20, TLSMS: 15, TotalMS: 40}, nil
	}
	t := core.PathTiming{TotalMS: 40 + c.added, Outbound: "DIRECT"}
	if strings.HasPrefix(req.Addr, "www.apple.com") {
		t.Outbound, t.TotalMS = "JP", 900 // far: not Linker's
	}
	return t, nil
}

func (c *pathCore) Test(ctx context.Context, tags []string, url string, timeout time.Duration) ([]core.Delay, error) {
	if c.lineMS == 0 {
		return []core.Delay{{Name: tags[0], Error: "timeout"}}, nil
	}
	return []core.Delay{{Name: tags[0], MS: c.lineMS}}, nil
}

func (c *pathCore) LookupDirect(ctx context.Context, name string) ([]netip.Addr, error) {
	if !strings.HasSuffix(name, ".example.com") || !strings.HasPrefix(name, "linker-") {
		return nil, errors.New("not a fresh name")
	}
	return nil, errors.New("NXDOMAIN")
}

func (c *pathCore) QueryDNS(ctx context.Context, name, qtype string) (*core.DNSResponse, error) {
	time.Sleep(c.dnsDelay)
	r := &core.DNSResponse{Rcode: "NOERROR"}
	if c.dnsAnswer != "" {
		r.Answers = []core.DNSRecord{{Name: name, Type: "A", Data: c.dnsAnswer}}
	}
	return r, nil
}

func speedService(t *testing.T, c *pathCore, perfFile ...string) *Service {
	t.Helper()
	on := true
	c.fakeCore = fakeCore{on: &on}
	cfg := Config{Home: t.TempDir(), Core: c, SystemProxy: nopProxy{}}
	if len(perfFile) > 0 {
		cfg.PerfFile = perfFile[0]
	}
	s, err := New(cfg)
	if err != nil {
		t.Fatal(err)
	}
	return s
}

func TestSpeedCheck(t *testing.T) {
	s := speedService(t, &pathCore{added: 10, lineMS: 120})
	sc, err := s.SpeedCheck(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if sc.Verdict != "ok" || sc.ReasonCode != "ok" || sc.Group != "Proxy" || sc.Node != "JP" {
		t.Fatalf("%+v", sc)
	}
	// Only the DIRECT sites count: the far line's 900 ms is not Linker's.
	if sc.AddedMS == nil || *sc.AddedMS != 10 || sc.Through == nil || sc.Through.Lost != 0 {
		t.Fatalf("added %v through %+v", sc.AddedMS, sc.Through)
	}
	if sc.Direct.Lost != 0 || sc.Direct.AvgMS != 20 || sc.Line == nil || sc.Line.Samples != 10 || sc.Line.AvgMS != 120 {
		t.Fatalf("direct %+v line %+v", sc.Direct, sc.Line)
	}
	if sc.DNSMS == nil || sc.DNSFailed || sc.LinkerDNSMS == nil || len(sc.Targets) != speedSiteCount {
		t.Fatalf("dns %v %v %v targets %+v", sc.DNSMS, sc.DNSFailed, sc.LinkerDNSMS, sc.Targets)
	}
	for _, tg := range sc.Targets {
		if tg.Host == "www.apple.com" && tg.Outbound != "JP" || tg.Direct.TotalMS != 40 || tg.Direct.DNSMS != 5 {
			t.Fatalf("%+v", tg)
		}
	}

	s = speedService(t, &pathCore{added: 400, lineMS: 120})
	if sc, _ := s.SpeedCheck(context.Background()); sc.Verdict != "linker" || sc.ReasonCode != "linker.overhead" || sc.ReasonArgs["added_ms"] != "400" {
		t.Fatalf("overhead: %+v", sc)
	}
	s = speedService(t, &pathCore{added: 10})
	if sc, _ := s.SpeedCheck(context.Background()); sc.Verdict != "line" || sc.ReasonCode != "line.down" {
		t.Fatalf("line down: %+v", sc)
	}
	// An older Helper or tunnel: said so, not guessed; the network is
	// measured from this process instead.
	old := dialLocal
	t.Cleanup(func() { dialLocal = old })
	dialLocal = func(context.Context, string, time.Duration) (time.Duration, error) { return 25 * time.Millisecond, nil }
	s = speedService(t, &pathCore{tooOld: true, lineMS: 120})
	if sc, _ := s.SpeedCheck(context.Background()); sc.Verdict != "unknown" || sc.Direct.AvgMS != 25 || sc.Line == nil || sc.Through != nil {
		t.Fatalf("too old: %+v", sc)
	}
	// Linker off: the network only, from this process. The memory a tunnel
	// saved before it ended (near the limit then, 20 minutes ago) is
	// reported with its age, as saved and stale.
	file := filepath.Join(t.TempDir(), "perf-samples.json")
	savedAt := time.Now().Add(-20 * time.Minute).UTC().Truncate(time.Second)
	saved, _ := json.Marshal(core.PerfSamples{IntervalSeconds: 10, LimitBytes: 45 << 20, Samples: []core.PerfSample{{At: savedAt, Used: 44 << 20, NearLimit: true}}})
	if err := os.WriteFile(file, saved, 0o600); err != nil {
		t.Fatal(err)
	}
	s = speedService(t, &pathCore{}, file)
	*s.core.(*pathCore).on = false
	if sc, _ := s.SpeedCheck(context.Background()); sc.Verdict != "off" || sc.Direct.AvgMS != 25 || sc.Line != nil || sc.Node != "" ||
		sc.Memory == nil || !sc.Memory.Saved || !sc.Memory.Stale || sc.Memory.AgeSeconds < 1190 || !sc.Memory.At.Equal(savedAt) {
		t.Fatalf("off: %+v %+v", sc, sc.Memory)
	}
	// Running, but its process does not answer for its samples: the saved
	// near-limit sample gives no linker.memory.
	s = speedService(t, &pathCore{added: 10, lineMS: 120}, file)
	if sc, _ := s.SpeedCheck(context.Background()); sc.Verdict != "ok" || sc.Memory == nil || !sc.Memory.Saved || !sc.Memory.Stale {
		t.Fatalf("saved memory judged: %+v %+v", sc, sc.Memory)
	}
	// From the running core: a fresh near-limit sample is judged, one that
	// is minutes old (the recorder stopped) is not.
	for _, tc := range []struct {
		age  time.Duration
		code string
	}{{5 * time.Second, "linker.memory"}, {3 * time.Minute, "ok"}} {
		pc := &perfPathCore{pathCore: &pathCore{added: 10, lineMS: 120}, at: time.Now().Add(-tc.age)}
		on := true
		pc.fakeCore = fakeCore{on: &on}
		s, err := New(Config{Home: t.TempDir(), Core: pc, SystemProxy: nopProxy{}})
		if err != nil {
			t.Fatal(err)
		}
		sc, _ := s.SpeedCheck(context.Background())
		if sc.ReasonCode != tc.code || sc.Memory == nil || sc.Memory.Saved || sc.Memory.Stale != (tc.age > time.Minute) {
			t.Fatalf("%s old: %+v %+v", tc.age, sc, sc.Memory)
		}
	}

	// Linker's DNS is judged only when it answers from its fake IPs: a
	// slow real answer came from a server, maybe over the line.
	s = speedService(t, &pathCore{added: 10, lineMS: 120, dnsAnswer: "93.184.216.34", dnsDelay: 300 * time.Millisecond})
	if sc, _ := s.SpeedCheck(context.Background()); sc.Verdict != "ok" || sc.LinkerDNSFake || sc.LinkerDNSMS == nil {
		t.Fatalf("real answer judged: %+v", sc)
	}
	s = speedService(t, &pathCore{added: 10, lineMS: 120, dnsAnswer: "198.18.0.7", dnsDelay: 300 * time.Millisecond})
	if sc, _ := s.SpeedCheck(context.Background()); sc.ReasonCode != "linker.dns" || !sc.LinkerDNSFake {
		t.Fatalf("slow fake answer: %+v", sc)
	}
}

// Calls while a check runs get its result: one check, not two.
func TestSpeedCheckShared(t *testing.T) {
	c := &pathCore{added: 10, lineMS: 50, wait: make(chan struct{})}
	s := speedService(t, c)
	var wg sync.WaitGroup
	res := make([]api.SpeedCheck, 2)
	for i := range res {
		wg.Add(1)
		go func() {
			defer wg.Done()
			res[i], _ = s.SpeedCheck(context.Background())
		}()
	}
	time.Sleep(100 * time.Millisecond)
	close(c.wait)
	wg.Wait()
	if !res[0].CheckedAt.Equal(res[1].CheckedAt) || res[0].Verdict != "ok" {
		t.Fatalf("%+v\n%+v", res[0], res[1])
	}
}

func TestSpeedVerdict(t *testing.T) {
	ms := func(v int) *int { return &v }
	good := api.Probe{Samples: 10, AvgMS: 30}
	line := &api.Probe{Samples: 10, AvgMS: 200}
	for _, tc := range []struct {
		f    speedFacts
		code string
	}{
		{speedFacts{running: true, direct: api.Probe{Samples: 4, Lost: 4, Bad: true}}, "offline"},
		{speedFacts{running: true, direct: api.Probe{Samples: 4, Lost: 4, Bad: true}, pastOK: 1}, "network.slow"},
		{speedFacts{running: true, direct: api.Probe{Samples: 10, AvgMS: 400, Bad: true}, added: ms(500)}, "network.slow"},
		{speedFacts{direct: good}, "off"},
		{speedFacts{running: true, direct: good, unknown: "too old"}, "unknown"},
		{speedFacts{running: true, direct: good, dnsFailed: true}, "network.dns"},
		{speedFacts{running: true, direct: good, dnsMS: ms(3000)}, "network.dns"},
		{speedFacts{running: true, direct: good, line: &api.Probe{Samples: 10, Lost: 10, Bad: true}, node: "JP"}, "line.down"},
		{speedFacts{running: true, direct: good, line: &api.Probe{Samples: 10, Lost: 5, Bad: true}, added: ms(400)}, "line.unstable"},
		{speedFacts{running: true, direct: good, line: line, mem: &api.SpeedCheckMemory{Used: 42 << 20, Limit: 45 << 20, NearLimit: true}}, "linker.memory"},
		{speedFacts{running: true, direct: good, mem: &api.SpeedCheckMemory{GCCPU: 0.4}}, "linker.memory"},
		{speedFacts{running: true, direct: good, throughFails: 2, directSites: 3}, "linker.fails"},
		// Sites answer past Linker but fail through it: Linker, not the DNS.
		{speedFacts{running: true, direct: good, throughFails: 4, directSites: 4, pastOK: 4, dnsFailed: true}, "linker.fails"},
		{speedFacts{running: true, direct: good, throughFails: 4, directSites: 4, pastOK: 4, dnsFailed: true, line: &api.Probe{Samples: 10, Lost: 10}}, "linker.fails"},
		// The coordinator's case: the DNS server set in Linker fails, the
		// sites answer past Linker and fail through it: Linker's DNS setting.
		{speedFacts{running: true, direct: good, throughFails: 4, directSites: 4, pastOK: 4, dnsFailed: true, ownDNS: true}, "linker.dns_direct"},
		// A direct DNS server set in Linker that fails is Linker's setting.
		{speedFacts{running: true, direct: good, dnsFailed: true, ownDNS: true}, "linker.dns_direct"},
		{speedFacts{running: true, direct: good, dnsMS: ms(3000), ownDNS: true}, "linker.dns_direct"},
		{speedFacts{running: true, direct: good, throughFails: 1, directSites: 3, added: ms(20)}, "ok"},
		{speedFacts{running: true, direct: good, added: ms(151)}, "linker.overhead"},
		{speedFacts{running: true, direct: good, linkerDNS: ms(500)}, "linker.dns"},
		{speedFacts{running: true, direct: good, line: line, added: ms(12), linkerDNS: ms(1)}, "ok"},
	} {
		v, code, _, reason := speedVerdict(tc.f)
		if code != tc.code || !strings.HasPrefix(code, v) || reason == "" || !strings.HasSuffix(reason, ".") {
			t.Errorf("%+v: %s %s %q", tc.f, v, code, reason)
		}
	}
}

func TestSpeedSites(t *testing.T) {
	if got := speedSites([]string{region.China}); len(got) != 4 || got[0] != "www.baidu.com" || got[2] != "www.apple.com" {
		t.Fatal(got)
	}
	if got := speedSites(nil); len(got) != 3 || got[0] != "www.apple.com" {
		t.Fatal(got)
	}
	for _, s := range SpeedSites {
		if err := core.ValidatePathCheck(core.PathCheck{Addr: s.Host + ":443", Through: true}); err != nil {
			t.Errorf("%s: %v", s.Host, err)
		}
	}
}

func TestOwnDirectDNS(t *testing.T) {
	for _, tc := range []struct {
		in   []string
		want bool
	}{{nil, false}, {[]string{"system"}, false}, {[]string{"local"}, false}, {[]string{"223.5.5.5"}, true}, {[]string{"https://dns.alidns.com/dns-query", "system"}, false}} {
		if got := ownDirectDNS(tc.in); got != tc.want {
			t.Errorf("%v: %v", tc.in, got)
		}
	}
}

// perfPathCore is a pathCore whose process answers for its samples: one,
// near the memory limit, taken at at.
type perfPathCore struct {
	*pathCore
	at time.Time
}

func (c *perfPathCore) PerfSamples() (core.PerfSamples, error) {
	return core.PerfSamples{IntervalSeconds: 10, LimitBytes: 45 << 20, Samples: []core.PerfSample{{At: c.at, Used: 44 << 20, NearLimit: true}}}, nil
}
