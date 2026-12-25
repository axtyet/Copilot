package profile

import "testing"

func TestFallbackGroupsImportTimeout(t *testing.T) {
	p, _, err := FromClash([]byte(`
proxies:
  - {name: HK, type: ss, server: hk.example.com, port: 8388, cipher: aes-128-gcm, password: pw}
  - {name: JP, type: ss, server: jp.example.com, port: 8388, cipher: aes-128-gcm, password: pw}
proxy-groups:
  - {name: Backup, type: fallback, proxies: [HK, JP], url: "https://cp.example.com/generate_204", interval: 300, timeout: 2500}
rules:
  - MATCH,Backup
`))
	if err != nil {
		t.Fatal(err)
	}
	g := p.Groups[0]
	if g.Type != GroupFallback || g.Timeout != 2500 || g.Interval != "300s" || g.URL == "" {
		t.Fatalf("clash fallback: %+v", g)
	}
	p, _, err = FromSurge([]byte(`[Proxy]
HK = ss, hk.example.com, 8388, encrypt-method=aes-128-gcm, password=pw
JP = ss, jp.example.com, 8388, encrypt-method=aes-128-gcm, password=pw

[Proxy Group]
Backup = fallback, HK, JP, url=https://cp.example.com/generate_204, interval=300, timeout=2.5

[Rule]
FINAL,Backup
`))
	if err != nil {
		t.Fatal(err)
	}
	for _, g := range p.Groups {
		if g.Name == "Backup" {
			if g.Type != GroupFallback || g.Timeout != 2500 || g.Interval != "5m0s" {
				t.Fatalf("surge fallback: %+v", g)
			}
			if _, err := p.Resolve(nil); err != nil {
				t.Fatal(err)
			}
			return
		}
	}
	t.Fatalf("surge: no Backup group: %+v", p.Groups)
}
