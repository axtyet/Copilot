package daemon

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"net"
	"net/netip"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/compile"
	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/profile"
	"github.com/chenhg5/linker/internal/region"
)

// speedSite is a site the speed check connects to: an HTTPS front page
// that needs no login. Region: a site near people whose profile sends
// that country's sites directly; none: a global one.
type speedSite struct {
	Host   string
	Region string
}

// SpeedSites are every site the speed check may use (speedSites picks).
var SpeedSites = []speedSite{
	{"www.baidu.com", region.China},
	{"www.qq.com", region.China},
	{"ya.ru", region.Russia},
	{"www.apple.com", ""},
	{"www.cloudflare.com", ""},
	{"www.microsoft.com", ""},
}

// speedLinkerDNSName is asked of Linker's DNS as an app would ask it.
const speedLinkerDNSName = "www.google.com"

// The speed check's budget and what it calls slow.
const (
	speedBudget     = 10 * time.Second
	speedRounds     = 3
	speedLineTests  = 10
	speedSiteCount  = 4
	speedAddedBadMS = 150  // Linker adds this much to a connection
	speedDNSBadMS   = 1500 // a fresh lookup on the network's DNS
	speedFakeBadMS  = 200  // an answer from Linker's own DNS
	speedGCBad      = 0.25 // the collector's share of the core's CPU
	// speedMemoryFresh: a sample older than this (seconds; samples come
	// every 10) is not the memory now.
	speedMemoryFresh = 30
)

// speedSites are the sites near the person (by the countries the profile
// sends directly, at most two), then global ones, speedSiteCount in all.
func speedSites(direct []string) []string {
	var out []string
	for _, s := range SpeedSites {
		if s.Region != "" && slices.Contains(direct, s.Region) && len(out) < 2 {
			out = append(out, s.Host)
		}
	}
	for _, s := range SpeedSites {
		if s.Region == "" && len(out) < speedSiteCount {
			out = append(out, s.Host)
		}
	}
	return out
}

// speedRun is a speed check under way, which later callers wait for.
type speedRun struct {
	done chan struct{}
	res  api.SpeedCheck
	err  error
}

// SpeedCheck is POST /v1/diagnostics/speedcheck. A call while one runs
// gets that one's result.
func (s *Service) SpeedCheck(ctx context.Context) (api.SpeedCheck, error) {
	s.speedMu.Lock()
	run := s.speedRun
	if run == nil {
		run = &speedRun{done: make(chan struct{})}
		s.speedRun = run
		go func() {
			// Not the caller's context: a caller that leaves does not end
			// the others' check.
			cctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), speedBudget+5*time.Second)
			run.res, run.err = s.speedCheck(cctx)
			cancel()
			s.speedMu.Lock()
			s.speedRun = nil
			s.speedMu.Unlock()
			close(run.done)
		}()
	}
	s.speedMu.Unlock()
	select {
	case <-run.done:
		return run.res, run.err
	case <-ctx.Done():
		return api.SpeedCheck{}, ctx.Err()
	}
}

func (s *Service) speedCheck(ctx context.Context) (api.SpeedCheck, error) {
	start := time.Now()
	sc := api.SpeedCheck{CheckedAt: start.UTC()}
	ctx, cancel := context.WithTimeout(ctx, speedBudget)
	defer cancel()
	running := s.core.Running()
	live, liveErr := s.liveGroups(running) // before s.mu: it can ask the Helper
	s.mu.Lock()
	direct := localDirect(s.prof)
	ownDNS := ownDirectDNS(s.prof.DNS.Direct)
	sites := speedSites(direct)
	groups, _ := s.groupsFrom(running, live, liveErr)
	testURL := s.prof.TestURL
	s.mu.Unlock()
	group, node := mainGroup(groups)
	if node == profile.PolicyDirect || node == profile.PolicyReject {
		node = ""
	}

	f := speedFacts{running: running, ownDNS: ownDNS}
	pc, _ := s.core.(core.PathChecker)
	if f.running && pc != nil {
		// Is the core able to? (An older Helper or tunnel is not.)
		if _, err := pc.CheckPath(ctx, core.PathCheck{Addr: localTargets(direct)[0], TimeoutMS: 2000}); errors.Is(err, core.ErrTooOld) {
			pc = nil
		}
	}
	if !f.running || pc == nil {
		// From this process: on a phone with the VPN off, and on a
		// computer, the network as it is without Linker.
		sc.Direct = s.probeLocal(ctx)
		if f.running {
			f.unknown = core.ErrTooOld.Error()
		}
	}
	if f.running {
		sc.Group, sc.Node = group, node
		var wg sync.WaitGroup
		if pc != nil {
			wg.Add(2)
			go func() {
				defer wg.Done()
				sc.Direct = s.probeLocalWith(ctx, func(target string, timeout time.Duration) (time.Duration, error) {
					t, err := pc.CheckPath(ctx, core.PathCheck{Addr: target, TimeoutMS: int(timeout / time.Millisecond)})
					if err == nil && t.Error != "" {
						err = errors.New(t.Error)
					}
					return time.Duration(t.ConnectMS) * time.Millisecond, err
				})
			}()
			go func() {
				defer wg.Done()
				sc.Targets = checkSites(ctx, pc, sites)
			}()
		}
		if node != "" {
			wg.Add(1)
			go func() {
				defer wg.Done()
				p := s.probeLineN(ctx, node, testURL, speedLineTests)
				sc.Line = &p
			}()
		}
		wg.Add(1)
		go func() {
			defer wg.Done()
			sc.DNSMS, sc.DNSFailed, sc.LinkerDNSMS, sc.LinkerDNSFake = s.checkDNS(ctx)
		}()
		wg.Wait()
	}

	// The core's latest memory, with its age. Only a fresh one from a
	// running core that answered is judged: the file a tunnel saved before
	// it went may be an hour old.
	if smp := s.Samples(); len(smp.Samples) > 0 {
		n := len(smp.Samples)
		last := smp.Samples[n-1]
		age := max(0, int(time.Since(last.At).Seconds()))
		sc.Memory = &api.SpeedCheckMemory{Used: last.Used, Limit: smp.LimitBytes, NearLimit: last.NearLimit, GCCPU: last.GCCPU,
			At: last.At, AgeSeconds: age, Saved: smp.Saved,
			Stale: smp.Saved || !f.running || age > speedMemoryFresh}
		sc.SamplesMinutes = int(last.At.Sub(smp.Samples[0].At).Minutes())
	}
	if f.running && pc != nil {
		sc.Through, sc.AddedMS, f.throughFails, f.directSites = throughOf(sc.Targets)
	}
	for _, t := range sc.Targets {
		if t.Direct.Error == "" {
			f.pastOK++
		}
	}
	f.direct, f.line, f.added, f.dnsMS, f.dnsFailed, f.node = sc.Direct, sc.Line, sc.AddedMS, sc.DNSMS, sc.DNSFailed, node
	if sc.Memory != nil && !sc.Memory.Stale {
		f.mem = sc.Memory
	}
	if sc.LinkerDNSFake {
		f.linkerDNS = sc.LinkerDNSMS // only a fake IP answer is Linker's alone
	}
	if f.running && pc != nil && len(sc.Targets) == 0 {
		f.unknown = "the check got no time to measure"
	}
	sc.Verdict, sc.ReasonCode, sc.ReasonArgs, sc.Reason = speedVerdict(f)
	sc.TookMS = int(time.Since(start).Milliseconds())
	return sc, nil
}

// mainGroup is the main (first select) group and the line it uses.
func mainGroup(groups []core.GroupState) (group, node string) {
	for _, g := range groups {
		if g.Type == profile.GroupSelect {
			if g.Now != "" {
				return g.Name, g.Now
			}
			return g.Name, g.Selected
		}
	}
	return "", ""
}

// probeLineN tests the line n times, two at a time, within ctx.
func (s *Service) probeLineN(ctx context.Context, node, url string, n int) api.Probe {
	p := api.Probe{Target: node}
	var mu sync.Mutex
	var ms []int
	var wg sync.WaitGroup
	for lane := 0; lane < 2; lane++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for i := lane; i < n && ctx.Err() == nil; i += 2 {
				res, err := s.core.Test(ctx, []string{node}, url, 3*time.Second)
				mu.Lock()
				p.Samples++
				if err != nil || len(res) == 0 || res[0].Error != "" || res[0].MS == 0 {
					p.Lost++
				} else {
					ms = append(ms, res[0].MS)
				}
				mu.Unlock()
			}
		}()
	}
	wg.Wait()
	summarize(&p, ms)
	p.Bad = p.Samples > 0 && (p.Lost*100 >= lineLossPct*p.Samples || p.JitterMS > lineJitterMS || p.AvgMS > lineAvgMS)
	return p
}

// checkDNS times a fresh lookup on the direct DNS server (a random name
// under example.com, which no cache has: NXDOMAIN is an answer) and an
// answer from Linker's DNS as an app asks it.
func (s *Service) checkDNS(ctx context.Context) (fresh *int, failed bool, linker *int, fake bool) {
	if d, ok := s.core.(core.DirectLookup); ok {
		var b [6]byte
		_, _ = rand.Read(b[:])
		name := "linker-" + hex.EncodeToString(b[:]) + ".example.com"
		start := time.Now()
		_, err := d.LookupDirect(ctx, name)
		ms := core.Millis(time.Since(start))
		if err == nil || strings.Contains(err.Error(), "NXDOMAIN") {
			fresh = &ms
		} else {
			failed = true
		}
	}
	if r, ok := s.core.(core.DNSResolver); ok {
		start := time.Now()
		if resp, err := r.QueryDNS(ctx, speedLinkerDNSName, "A"); err == nil {
			ms := core.Millis(time.Since(start))
			linker, fake = &ms, fakeAnswer(resp)
		}
	}
	return fresh, failed, linker, fake
}

// fakeAnswer: Linker's DNS answered from its fake IP range, without
// asking anyone. Any other answer came from a DNS server, perhaps over the
// line, so its time is not Linker's own.
func fakeAnswer(r *core.DNSResponse) bool {
	fake4, fake6 := netip.MustParsePrefix(compile.FakeIPv4), netip.MustParsePrefix(compile.FakeIPv6)
	for _, a := range r.Answers {
		if ip, err := netip.ParseAddr(a.Data); err == nil && (fake4.Contains(ip) || fake6.Contains(ip)) {
			return true
		}
	}
	return false
}

// checkSites connects to each site, all at once, speedRounds times past
// Linker and through it.
func checkSites(ctx context.Context, pc core.PathChecker, sites []string) []api.SpeedTarget {
	out := make([]api.SpeedTarget, len(sites))
	var wg sync.WaitGroup
	for i, host := range sites {
		wg.Add(1)
		go func() {
			defer wg.Done()
			addr := net.JoinHostPort(host, "443")
			var past, through []core.PathTiming
			for r := 0; r < speedRounds && ctx.Err() == nil; r++ {
				timeout := 4000
				if dl, ok := ctx.Deadline(); ok {
					timeout = min(timeout, int(time.Until(dl).Milliseconds()))
				}
				if timeout < 200 {
					break
				}
				t, err := pc.CheckPath(ctx, core.PathCheck{Addr: addr, TLS: true, TimeoutMS: timeout})
				if err != nil {
					t.Error = err.Error()
				}
				past = append(past, t)
				t, err = pc.CheckPath(ctx, core.PathCheck{Addr: addr, Through: true, TimeoutMS: timeout})
				if err != nil {
					t.Error = err.Error()
				}
				through = append(through, t)
			}
			st := api.SpeedTarget{Host: host, Direct: medianTiming(past), Through: medianTiming(through)}
			for _, t := range through {
				if t.Outbound != "" {
					st.Outbound = t.Outbound
				}
			}
			out[i] = st
		}()
	}
	wg.Wait()
	return out
}

// medianTiming is the median of each step over the rounds that worked;
// with none, the last error.
func medianTiming(ts []core.PathTiming) api.SpeedTiming {
	var dns, conn, tlsMS, total []int
	var last string
	for _, t := range ts {
		if t.Error != "" {
			last = t.Error
			continue
		}
		dns, conn, tlsMS, total = append(dns, t.DNSMS), append(conn, t.ConnectMS), append(tlsMS, t.TLSMS), append(total, t.TotalMS)
	}
	if len(total) == 0 {
		if last == "" {
			last = "not measured"
		}
		return api.SpeedTiming{Error: last}
	}
	return api.SpeedTiming{DNSMS: median(dns), ConnectMS: median(conn), TLSMS: median(tlsMS), TotalMS: median(total)}
}

func median(v []int) int {
	if len(v) == 0 {
		return 0
	}
	v = slices.Clone(v)
	slices.Sort(v)
	if len(v)%2 == 1 {
		return v[len(v)/2]
	}
	return (v[len(v)/2-1] + v[len(v)/2]) / 2
}

// throughOf sums up the sites the rules send DIRECT: their connections
// through Linker as a Probe, and what Linker adds (median through less
// median past). fails counts those that answered past Linker but not
// through it, of sites such sites.
func throughOf(ts []api.SpeedTarget) (p *api.Probe, added *int, fails, sites int) {
	var through, past []int
	p = &api.Probe{Target: "DIRECT"}
	for _, t := range ts {
		if t.Outbound != "" && t.Outbound != profile.PolicyDirect {
			continue
		}
		if t.Direct.Error != "" {
			continue // the site itself does not answer: not Linker's
		}
		sites++
		p.Samples++
		if t.Through.Error != "" {
			p.Lost++
			fails++
			continue
		}
		through, past = append(through, t.Through.TotalMS), append(past, t.Direct.TotalMS)
	}
	if sites == 0 {
		return nil, nil, 0, 0
	}
	summarize(p, through)
	if len(through) > 0 {
		a := max(0, median(through)-median(past))
		added = &a
	}
	p.Bad = fails > 0 || (added != nil && *added > speedAddedBadMS)
	return p, added, fails, sites
}

// ownDirectDNS: none of the direct DNS servers is the system's resolver.
func ownDirectDNS(servers []string) bool {
	for _, d := range servers {
		if d == "system" || d == "local" {
			return false
		}
	}
	return len(servers) > 0
}

// speedFacts is what speedVerdict judges.
type speedFacts struct {
	running bool
	// unknown: the core could not measure, and why.
	unknown      string
	direct       api.Probe
	pastOK       int // sites that answered past Linker
	line         *api.Probe
	node         string
	throughFails int
	directSites  int
	added        *int
	dnsMS        *int
	dnsFailed    bool
	// ownDNS: the direct DNS server is one set in Linker, not the system's
	// (the network's), so when it fails, Linker's setting does.
	ownDNS    bool
	linkerDNS *int
	mem       *api.SpeedCheckMemory
}

// speedVerdict says which part is slow, the first that applies of:
// offline, network.slow, off, unknown, linker.dns_direct, linker.fails,
// network.dns, line, linker; else ok.
func speedVerdict(f speedFacts) (verdict, code string, args map[string]string, reason string) {
	d := f.direct
	a := func(kv ...any) map[string]string {
		m := map[string]string{}
		for i := 0; i+1 < len(kv); i += 2 {
			m[kv[i].(string)] = fmt.Sprint(kv[i+1])
		}
		return m
	}
	switch {
	case d.Samples > 0 && d.Lost == d.Samples && f.pastOK == 0:
		return "offline", "offline", nil, "Nothing answers past Linker: this device is offline."
	case d.Bad:
		return "network", "network.slow", a("avg_ms", d.AvgMS, "lost", d.Lost, "samples", d.Samples, "jitter_ms", d.JitterMS),
			fmt.Sprintf("The network itself is slow: connections past Linker take %d ms on average (%d of %d lost).", d.AvgMS, d.Lost, d.Samples)
	case !f.running:
		return "off", "off", a("avg_ms", d.AvgMS), fmt.Sprintf("Linker is off; the network answers in %d ms.", d.AvgMS)
	case f.unknown != "":
		return "unknown", "unknown", a("error", f.unknown), "Linker could not measure: " + f.unknown + "."
	// A direct DNS server set in Linker that fails is Linker's setting,
	// whatever else fails with it.
	case f.dnsFailed && f.ownDNS:
		return "linker", "linker.dns_direct", nil, "The DNS server set in Linker for direct sites did not answer a fresh lookup; without Linker the network's own DNS is used."
	case f.dnsMS != nil && *f.dnsMS > speedDNSBadMS && f.ownDNS:
		return "linker", "linker.dns_direct", a("ms", *f.dnsMS), fmt.Sprintf("The DNS server set in Linker for direct sites is slow: a fresh lookup took %d ms.", *f.dnsMS)
	case f.throughFails > 0 && f.throughFails*2 >= f.directSites:
		// Before the network's DNS: the sites resolve and answer past
		// Linker, so whatever the DNS does, it is Linker that fails them.
		return "linker", "linker.fails", a("failed", f.throughFails, "sites", f.directSites),
			fmt.Sprintf("Sites that answer past Linker fail through it (%d of %d).", f.throughFails, f.directSites)
	case f.dnsFailed:
		return "network", "network.dns", nil, "The network's DNS did not answer a fresh lookup."
	case f.dnsMS != nil && *f.dnsMS > speedDNSBadMS:
		return "network", "network.dns", a("ms", *f.dnsMS), fmt.Sprintf("The network's DNS is slow: a fresh lookup took %d ms.", *f.dnsMS)
	case f.line != nil && f.line.Samples > 0 && f.line.Lost == f.line.Samples:
		return "line", "line.down", a("node", f.node), fmt.Sprintf("The line %s does not answer.", f.node)
	case f.line != nil && f.line.Bad:
		l := f.line
		return "line", "line.unstable", a("node", f.node, "avg_ms", l.AvgMS, "lost", l.Lost, "samples", l.Samples, "jitter_ms", l.JitterMS),
			fmt.Sprintf("The line %s is slow or unstable: %d ms on average, %d of %d tests lost.", f.node, l.AvgMS, l.Lost, l.Samples)
	case f.mem != nil && f.mem.NearLimit:
		return "linker", "linker.memory", a("used_mb", f.mem.Used>>20, "limit_mb", f.mem.Limit>>20),
			fmt.Sprintf("Linker's memory is near its limit (%d of %d MB): it spends its time collecting memory, and iOS may end it.", f.mem.Used>>20, f.mem.Limit>>20)
	case f.mem != nil && f.mem.GCCPU > speedGCBad:
		pct := int(f.mem.GCCPU*100 + 0.5)
		return "linker", "linker.memory", a("gc_pct", pct), fmt.Sprintf("Linker spends %d%% of its CPU time collecting memory.", pct)
	case f.added != nil && *f.added > speedAddedBadMS:
		return "linker", "linker.overhead", a("added_ms", *f.added), fmt.Sprintf("Linker adds %d ms to each new connection.", *f.added)
	case f.linkerDNS != nil && *f.linkerDNS > speedFakeBadMS:
		return "linker", "linker.dns", a("ms", *f.linkerDNS), fmt.Sprintf("Linker's DNS takes %d ms to answer.", *f.linkerDNS)
	}
	args = a("avg_ms", d.AvgMS)
	reason = fmt.Sprintf("Nothing is slow: the network answers in %d ms", d.AvgMS)
	if f.added != nil {
		args["added_ms"] = fmt.Sprint(*f.added)
		reason += fmt.Sprintf(", Linker adds %d ms", *f.added)
	}
	if f.line != nil && f.line.AvgMS > 0 {
		args["line_ms"] = fmt.Sprint(f.line.AvgMS)
		reason += fmt.Sprintf(", the line answers in %d ms", f.line.AvgMS)
	}
	return "ok", "ok", args, reason + "."
}
