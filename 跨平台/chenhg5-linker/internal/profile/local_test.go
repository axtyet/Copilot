package profile

import (
	"strings"
	"testing"
)

func TestImportLocalListsOnlyDifferentSettings(t *testing.T) {
	cur := Default()
	cur.DNS.Hosts = map[string]HostValue{"nas.test": {"10.0.0.2"}}
	imp, _, err := ClashForImport([]byte("mode: rule\nproxies: [{name: A, type: http, server: 192.0.2.1, port: 8080}]\nhosts: {NAS.test: 10.0.0.2}\n"))
	if err != nil {
		t.Fatal(err)
	}
	// Same mode, and the same hosts once normalized: nothing to choose.
	p, settings := ImportLocal(cur, imp, nil)
	if len(settings) != 0 {
		t.Fatalf("settings = %+v", settings)
	}
	if p.Mode != ModeRule || p.TestURL != DefaultTestURL || len(p.Proxies) != 1 {
		t.Fatalf("merged profile = %+v", p)
	}
	if _, err := p.Resolve(nil); err != nil {
		t.Fatal(err)
	}
}

func TestSurgeProxyTestURL(t *testing.T) {
	p, _, err := SurgeForImport([]byte("[General]\nproxy-test-url = http://probe.test/204\n[Proxy]\nA = http, 192.0.2.1, 8080\n"))
	if err != nil || p.TestURL != "http://probe.test/204" || p.Mode != "" {
		t.Fatalf("test url %q mode %q err %v", p.TestURL, p.Mode, err)
	}
	p, warns, err := FromSurge([]byte("[General]\nproxy-test-url = ftp://probe.test/\n[Proxy]\nA = http, 192.0.2.1, 8080\n[Rule]\nFINAL,A\n"))
	if err != nil || p.TestURL != DefaultTestURL || p.Mode != ModeRule {
		t.Fatalf("test url %q mode %q err %v", p.TestURL, p.Mode, err)
	}
	if len(warns) != 1 || !strings.Contains(warns[0].Reason, "proxy-test-url") {
		t.Fatalf("warnings = %+v", warns)
	}
}

func TestCheckLocalKeys(t *testing.T) {
	if err := CheckLocalKeys(LocalKeys); err != nil {
		t.Fatal(err)
	}
	if err := CheckLocalKeys([]string{"listen"}); err == nil {
		t.Fatal("listen accepted: it is always kept")
	}
}
