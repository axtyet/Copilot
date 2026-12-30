package daemon

import (
	"context"
	"fmt"
	"net/netip"
	"time"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/compile"
	"github.com/chenhg5/linker/internal/core"
	"github.com/chenhg5/linker/internal/route"
)

var fakeRanges = []netip.Prefix{netip.MustParsePrefix(compile.FakeIPv4), netip.MustParsePrefix(compile.FakeIPv6)}

func isFakeIP(s string) bool {
	ip, err := netip.ParseAddr(s)
	if err != nil {
		return false
	}
	for _, p := range fakeRanges {
		if p.Contains(ip) {
			return true
		}
	}
	return false
}

// DNSQuery explains which DNS server answers a name and, while the core
// runs, asks it.
func (s *Service) DNSQuery(ctx context.Context, req api.DNSQuery) (*api.DNSQueryResult, error) {
	// With the overlay: the network policy's hosts and the modules' DNS
	// settings are what the core answers with.
	s.mu.Lock()
	r, err := s.resolve(s.withOverlay(s.prof))
	c := s.core
	pol, polHosts := s.netOv.policy, s.netOv.hosts
	s.mu.Unlock()
	if err != nil {
		return nil, errorf(api.CodeInvalid, "", "%v", err)
	}
	ex, err := route.ExplainDNS(r, req.Name, req.Type)
	if err != nil {
		return nil, errorf(api.CodeBadRequest, "", "%v", err)
	}
	if _, mine := polHosts[ex.Match]; mine && (ex.Step == route.DNSStepHosts || ex.Step == route.DNSStepAlias) {
		ex.NetworkPolicy = pol
		ex.Reason += fmt.Sprintf(" (network policy %q)", pol)
	}
	out := &api.DNSQueryResult{DNSExplanation: *ex}
	d, ok := c.(core.DNSResolver)
	switch {
	case c == nil || !c.Running():
		out.LiveError = "the core is not running; start it to see the answer"
		return out, nil
	case !ok:
		out.LiveError = "this core cannot answer DNS queries"
		return out, nil
	}
	qctx, cancel := context.WithTimeout(ctx, 6*time.Second)
	defer cancel()
	resp, err := d.QueryDNS(qctx, ex.Name, ex.Type)
	if err != nil {
		out.LiveError = err.Error()
		return out, nil
	}
	out.Live, out.Rcode, out.Answers = true, resp.Rcode, resp.Answers
	// What the app really got decides, not the expectation.
	out.FakeIP = false
	for _, a := range resp.Answers {
		if (a.Type == "A" || a.Type == "AAAA") && isFakeIP(a.Data) {
			out.FakeIP = true
		}
	}
	return out, nil
}
