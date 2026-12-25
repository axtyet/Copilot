package integration

import (
	"fmt"
	"net"
	"strings"
	"testing"

	"github.com/miekg/dns"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/cli"
)

// dnsStub answers every A query with addr, so no test needs the internet.
func dnsStub(t *testing.T, addr string) string {
	t.Helper()
	pc, err := net.ListenPacket("udp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	srv := &dns.Server{PacketConn: pc, Handler: dns.HandlerFunc(func(w dns.ResponseWriter, q *dns.Msg) {
		m := new(dns.Msg)
		m.SetReply(q)
		if q.Question[0].Qtype == dns.TypeA {
			rr, _ := dns.NewRR(fmt.Sprintf("%s 60 IN A %s", q.Question[0].Name, addr))
			m.Answer = append(m.Answer, rr)
		}
		_ = w.WriteMsg(m)
	})}
	go func() { _ = srv.ActivateAndServe() }()
	t.Cleanup(func() { _ = srv.Shutdown() })
	return pc.LocalAddr().String()
}

func TestDNSSettingsAndQuery(t *testing.T) {
	h := newHarness(t)
	corp := dnsStub(t, "10.9.8.7")

	// Editing hosts and per-domain servers: dry run changes nothing.
	if code, _, errs := h.run("dns", "host-set", "--name", "Router.LAN", "--value", "192.168.1.1", "--dry-run"); code != cli.ExitDryRun {
		t.Fatalf("dry run: exit %d %s", code, errs)
	}
	var ch api.Change
	h.ok(&ch, "dns", "host-set", "--name", "Router.LAN", "--value", "192.168.1.1")
	h.ok(&ch, "dns", "host-set", "--name", "*.dev.test", "--value", "127.0.0.1", "--value", "::1")
	h.ok(&ch, "dns", "policy-add", "--match", "+.corp.example", "--server", corp)
	if code, _, _ := h.run("dns", "host-set", "--name", "bad", "--value", "not an ip!"); code != cli.ExitInvalid {
		t.Fatalf("bad hosts value: exit %d, want %d", code, cli.ExitInvalid)
	}
	if code, _, _ := h.run("dns", "host-remove", "--name", "ghost.test"); code != cli.ExitNotFound {
		t.Fatalf("remove unknown: exit %d", code)
	}
	var set api.Settings
	h.ok(&set, "settings", "show")
	if fmt.Sprint(set.DNSHosts["router.lan"]) != "[192.168.1.1]" || len(set.DNSPolicy) != 1 || set.DNSPolicy[0].Match != "corp.example" {
		t.Fatalf("settings = %+v", set)
	}
	// Other settings changes keep DNS edits (a client that does not know
	// the fields leaves them out).
	h.ok(&ch, "settings", "set", "--test-url", "http://127.0.0.1/204")
	h.ok(&set, "settings", "show")
	if len(set.DNSHosts) != 2 || len(set.DNSPolicy) != 1 {
		t.Fatalf("after settings set: %+v", set)
	}

	// Offline: the explanation, no answer.
	var q api.DNSQueryResult
	h.ok(&q, "dns", "query", "--name", "router.lan")
	if q.Step != "hosts" || q.Live || q.LiveError == "" || fmt.Sprint(q.Hosts) != "[192.168.1.1]" {
		t.Fatalf("offline query = %+v", q)
	}

	h.ok(&ch, "core", "start")
	h.ok(&q, "dns", "query", "--name", "api.dev.test", "--type", "AAAA")
	if !q.Live || q.Step != "hosts" || len(q.Answers) != 1 || q.Answers[0].Data != "::1" || q.FakeIP {
		t.Fatalf("hosts query = %+v", q)
	}
	h.ok(&q, "dns", "query", "--name", "git.corp.example")
	if !q.Live || q.Step != "policy" || q.Server != corp || len(q.Answers) != 1 || q.Answers[0].Data != "10.9.8.7" {
		t.Fatalf("policy query = %+v", q)
	}
	if code, out, errs := h.run("dns", "query", "--name", ""); code != cli.ExitUsage {
		t.Fatalf("empty name: exit %d %s %s", code, out, errs)
	}
	var shown struct {
		Hosts  map[string][]string `json:"hosts"`
		Policy []map[string]string `json:"policy"`
	}
	h.ok(&shown, "dns", "show")
	if len(shown.Hosts) != 2 || shown.Policy[0]["server"] != corp {
		t.Fatalf("dns show = %+v", shown)
	}
	h.ok(&ch, "dns", "host-remove", "--name", "*.dev.test")
	h.ok(&ch, "dns", "policy-remove", "--match", "corp.example")
	shown.Hosts, shown.Policy = nil, nil
	h.ok(&shown, "dns", "show")
	if len(shown.Hosts) != 1 || len(shown.Policy) != 0 || !strings.Contains(fmt.Sprint(shown.Hosts), "router.lan") {
		t.Fatalf("after removing: %+v", shown)
	}
	h.ok(&ch, "core", "stop")
}
