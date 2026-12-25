package profile

import (
	"encoding/json"
	"strings"
	"testing"
)

// A share-link node is written back as its link (and a name that
// overrides the link's own), without the empty node fields it has in
// memory; a structured node is written as before. Reading the result
// gives the same profile.
func TestURIEntryRoundTrip(t *testing.T) {
	in := `proxies:
  - uri: "trojan://pw-fixture@10.0.0.3:443?sni=example.com#tr1"
  - uri: "trojan://pw-fixture@10.0.0.4:443#from-link"
    name: renamed
  - {name: ss1, type: shadowsocks, server: 10.0.0.1, port: 8388, method: aes-128-gcm, password: pw-fixture}
groups:
  - {name: Proxy, type: select, proxies: [tr1, renamed, ss1]}
rules:
  - MATCH,Proxy
`
	p, err := Parse([]byte(in))
	if err != nil {
		t.Fatal(err)
	}
	out, err := p.Marshal()
	if err != nil {
		t.Fatal(err)
	}
	y := string(out)
	for _, bad := range []string{`name: ""`, `type: ""`, `server: ""`, "port: 0"} {
		if strings.Contains(y, bad) {
			t.Fatalf("written profile has %q:\n%s", bad, y)
		}
	}
	for _, want := range []string{"uri: trojan://pw-fixture@10.0.0.3:443?sni=example.com#tr1", "name: renamed", "name: ss1", "type: shadowsocks", "port: 8388"} {
		if !strings.Contains(y, want) {
			t.Fatalf("written profile lacks %q:\n%s", want, y)
		}
	}
	q, err := Parse(out)
	if err != nil {
		t.Fatal(err)
	}
	again, _ := q.Marshal()
	if string(again) != y {
		t.Fatalf("second round trip differs:\n%s\nvs\n%s", again, y)
	}
	for i, e := range q.Proxies {
		a, err1 := e.Resolve()
		b, err2 := p.Proxies[i].Resolve()
		if err1 != nil || err2 != nil || a.Name != b.Name || a.Server != b.Server || a.Password != b.Password {
			t.Fatalf("entry %d: %+v (%v) vs %+v (%v)", i, a, err1, b, err2)
		}
	}

	// JSON (the API) likewise.
	j, err := json.Marshal(p.Proxies)
	if err != nil {
		t.Fatal(err)
	}
	if s := string(j); strings.Contains(s, `"server":""`) || strings.Contains(s, `"type":""`) || !strings.Contains(s, `"uri":"trojan://pw-fixture@10.0.0.3:443?sni=example.com#tr1"`) || !strings.Contains(s, `"name":"renamed"`) || !strings.Contains(s, `"server":"10.0.0.1"`) {
		t.Fatalf("JSON: %s", s)
	}
	var back []ProxyEntry
	if err := json.Unmarshal(j, &back); err != nil || len(back) != 3 || back[1].URI == "" || back[1].Name != "renamed" || back[2].Server != "10.0.0.1" {
		t.Fatalf("JSON round trip: %+v %v", back, err)
	}
}
