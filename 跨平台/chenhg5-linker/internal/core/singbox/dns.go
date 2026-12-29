package singbox

import (
	"context"
	"fmt"
	"net/netip"
	"strings"

	"github.com/miekg/dns"
	"github.com/sagernet/sing-box/adapter"
	C "github.com/sagernet/sing-box/constant"
	"github.com/sagernet/sing/service"

	"github.com/chenhg5/linker/internal/core"
)

var (
	_ core.DNSResolver  = (*Core)(nil)
	_ core.DirectLookup = (*Core)(nil)
)

// LookupDirect implements core.DirectLookup: the name through the direct
// DNS server only, without the DNS rules (so never a fake IP).
func (c *Core) LookupDirect(ctx context.Context, name string) ([]netip.Addr, error) {
	c.mu.Lock()
	running, boxCtx := c.box != nil, c.ctx
	c.mu.Unlock()
	if !running || boxCtx == nil {
		return nil, core.ErrNotRunning
	}
	router := service.FromContext[adapter.DNSRouter](boxCtx)
	transports := service.FromContext[adapter.DNSTransportManager](boxCtx)
	if router == nil || transports == nil {
		return nil, fmt.Errorf("the core has no DNS router")
	}
	t, ok := transports.Transport(core.TagDNSDirect)
	if !ok {
		return nil, fmt.Errorf("the core has no direct DNS server")
	}
	ctx, cancel := context.WithTimeout(ctx, C.DNSTimeout)
	defer cancel()
	return router.Lookup(ctx, name, adapter.DNSQueryOptions{Transport: t, DisableReverseMapping: true})
}

// QueryDNS implements core.DNSResolver: it asks the core's DNS router in
// process, the way sing-box's own stats API does (so the query goes
// through the DNS rules), without needing that API: phone configs leave
// it out.
func (c *Core) QueryDNS(ctx context.Context, name, qtype string) (*core.DNSResponse, error) {
	c.mu.Lock()
	running, boxCtx := c.box != nil, c.ctx
	c.mu.Unlock()
	if !running || boxCtx == nil {
		return nil, core.ErrNotRunning
	}
	router := service.FromContext[adapter.DNSRouter](boxCtx)
	if router == nil {
		return nil, fmt.Errorf("the core has no DNS router")
	}
	if qtype == "" {
		qtype = "A"
	}
	t, ok := dns.StringToType[strings.ToUpper(qtype)]
	if !ok {
		return nil, fmt.Errorf("unknown query type %q", qtype)
	}
	ctx, cancel := context.WithTimeout(ctx, C.DNSTimeout)
	defer cancel()
	var msg dns.Msg
	msg.SetQuestion(dns.Fqdn(name), t)
	resp, err := router.Exchange(ctx, &msg, adapter.DNSQueryOptions{DisableReverseMapping: true})
	if err != nil {
		return nil, err
	}
	out := &core.DNSResponse{Rcode: dns.RcodeToString[resp.Rcode]}
	for _, rr := range resp.Answer {
		h := rr.Header()
		out.Answers = append(out.Answers, core.DNSRecord{
			Name: strings.TrimSuffix(h.Name, "."), Type: dns.TypeToString[h.Rrtype], TTL: h.Ttl,
			Data: strings.TrimSpace(rr.String()[len(h.String()):]),
		})
	}
	return out, nil
}
