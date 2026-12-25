package integration

import (
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// LNK-39: a name only a dns.policy server knows (an internal domain), sent
// DIRECT by a rule, must be reachable through the proxy port: the direct
// outbound has to resolve it with the policy's server, as `dns query` does.
func TestDNSPolicyAppliesToDirectConnections(t *testing.T) {
	h := newHarness(t)
	backend := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { io.WriteString(w, "internal ok") }))
	defer backend.Close()
	_, port, _ := net.SplitHostPort(strings.TrimPrefix(backend.URL, "http://"))
	corp := dnsStub(t, "127.0.0.1") // the only resolver that knows corp.test

	h.ok(nil, "dns", "policy-add", "--match", "+.corp.test", "--server", corp)
	h.ok(nil, "rule", "add", "--rule", "DOMAIN-SUFFIX,corp.test,DIRECT")
	h.ok(nil, "core", "start")

	var q struct {
		Answers []struct{ Data string } `json:"answers"`
	}
	h.ok(&q, "dns", "query", "--name", "app.corp.test")
	if len(q.Answers) == 0 || q.Answers[0].Data != "127.0.0.1" {
		t.Fatalf("dns query = %+v", q)
	}
	body, err := fetchVia(h.mixed, "http://app.corp.test:"+port+"/")
	if err != nil || body != "internal ok" {
		t.Fatalf("through the proxy: %q, %v (dns query answered %v)", body, err, q.Answers)
	}
}
