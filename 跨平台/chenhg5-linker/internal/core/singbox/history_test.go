package singbox

import (
	"sync/atomic"
	"testing"
	"time"

	"github.com/gofrs/uuid/v5"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/trafficcontrol"
	M "github.com/sagernet/sing/common/metadata"
)

func tracked(host string, up int64) *trafficcontrol.TrackerMetadata {
	id, _ := uuid.NewV4()
	u, d := new(atomic.Int64), new(atomic.Int64)
	u.Store(up)
	d.Store(up * 2)
	return &trafficcontrol.TrackerMetadata{
		ID:       id,
		Metadata: adapter.InboundContext{Network: "tcp", InboundType: "mixed", Inbound: "mixed-in", Domain: host, Source: M.ParseSocksaddrHostPort("192.0.2.50", 50000), SourceHostname: "TV.local", Destination: M.ParseSocksaddrHostPort("1.2.3.4", 443)},
		Upload:   u, Download: d,
		Chain:     []string{"node-a", "Proxy"}, // innermost first, as sing-box keeps it
		CreatedAt: time.Unix(100, 0), ClosedAt: time.Unix(105, 0),
	}
}

func hosts(t *testing.T, l *closedLog, list []*trafficcontrol.TrackerMetadata, since uint64) ([]string, uint64) {
	t.Helper()
	l.sync(list, nil)
	conns, next := l.since(since)
	var out []string
	for _, c := range conns {
		out = append(out, c.Host)
	}
	return out, next
}

func TestClosedLogCursor(t *testing.T) {
	l := newClosedLog()
	a, b, c := tracked("a.com", 1), tracked("b.com", 2), tracked("c.com", 3)

	got, cur := hosts(t, l, []*trafficcontrol.TrackerMetadata{a, b}, 0)
	if len(got) != 2 || got[0] != "a.com" || got[1] != "b.com" {
		t.Fatalf("first read = %v", got)
	}
	// Nothing new: nothing back, same cursor.
	got, cur2 := hosts(t, l, []*trafficcontrol.TrackerMetadata{a, b}, cur)
	if len(got) != 0 || cur2 != cur {
		t.Fatalf("idle read = %v, cursor %d -> %d", got, cur, cur2)
	}
	// The tracker dropped a from the front and appended c.
	got, cur = hosts(t, l, []*trafficcontrol.TrackerMetadata{b, c}, cur)
	if len(got) != 1 || got[0] != "c.com" {
		t.Fatalf("incremental read = %v", got)
	}
	// A cursor from another run (other epoch) gets everything remembered.
	got, _ = hosts(t, l, nil, cur^(1<<40))
	if len(got) != 3 {
		t.Fatalf("foreign cursor read = %v", got)
	}
	_ = cur
}

func TestClosedLogConversion(t *testing.T) {
	l := newClosedLog()
	l.sync([]*trafficcontrol.TrackerMetadata{tracked("x.com", 10)}, nil)
	conns, _ := l.since(0)
	c := conns[0]
	if c.SourceIP != "192.0.2.50" || c.SourcePort != "50000" || c.SourceName != "TV.local" {
		t.Fatalf("source = %+v", c)
	}
	if c.Host != "x.com" || c.DestIP != "1.2.3.4" || c.DestPort != "443" || c.Inbound != "mixed/mixed-in" {
		t.Fatalf("metadata = %+v", c)
	}
	if len(c.Chain) != 2 || c.Chain[0] != "Proxy" || c.Chain[1] != "node-a" {
		t.Fatalf("chain = %v, want outermost first", c.Chain)
	}
	if c.Rule != "final" || c.Upload != 10 || c.Download != 20 || !c.End.Equal(time.Unix(105, 0)) {
		t.Fatalf("conn = %+v", c)
	}
}

func TestClosedLogLimit(t *testing.T) {
	l := newClosedLog()
	var list []*trafficcontrol.TrackerMetadata
	for range closedLimit + 5 {
		list = append(list, tracked("h", 1))
	}
	l.sync(list, nil)
	if conns, _ := l.since(0); len(conns) != closedLimit {
		t.Fatalf("kept %d, want %d", len(conns), closedLimit)
	}
}
