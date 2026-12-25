package ruleset

import (
	"encoding/json"
	"reflect"
	"testing"
)

func rulesOf(t *testing.T, l *List) []map[string]any {
	t.Helper()
	var v struct {
		Version int              `json:"version"`
		Rules   []map[string]any `json:"rules"`
	}
	if err := json.Unmarshal(l.Data, &v); err != nil {
		t.Fatal(err)
	}
	if v.Version != 2 {
		t.Fatalf("version %d", v.Version)
	}
	return v.Rules
}

func strs(v any) []string {
	var out []string
	for _, x := range v.([]any) {
		out = append(out, x.(string))
	}
	return out
}

func TestSurgeClassical(t *testing.T) {
	l, err := Convert([]byte("# comment\nDOMAIN-SUFFIX,openai.com\nDOMAIN,chat.openai.com,Proxy\nDOMAIN-KEYWORD,openai\nIP-CIDR,91.108.4.0/22,no-resolve\nIP-CIDR6,2001:b28:f23d::/48\nUSER-AGENT,ChatGPT*\nPROCESS-NAME,Telegram\nDST-PORT,5222\n\n// note\nDOMAIN-SUFFIX,openai.com\n"))
	if err != nil {
		t.Fatal(err)
	}
	if l.Kind != "surge" || l.Format != FormatSource || l.Rules != 7 || l.Skipped != 1 {
		t.Fatalf("got %+v", l)
	}
	r := rulesOf(t, l)
	if len(r) != 3 {
		t.Fatalf("rules %v", r)
	}
	if !reflect.DeepEqual(strs(r[0]["domain_suffix"]), []string{"openai.com"}) ||
		!reflect.DeepEqual(strs(r[0]["ip_cidr"]), []string{"91.108.4.0/22", "2001:b28:f23d::/48"}) {
		t.Fatalf("dest rule %v", r[0])
	}
	if !reflect.DeepEqual(strs(r[1]["process_name"]), []string{"Telegram"}) {
		t.Fatalf("process rule %v", r[1])
	}
}

func TestDomainSet(t *testing.T) {
	l, err := Convert([]byte(".google.com\nyoutube.com\n+.gstatic.com\n1.1.1.1\n"))
	if err != nil {
		t.Fatal(err)
	}
	if l.Kind != "domains" || l.Rules != 4 {
		t.Fatalf("got %+v", l)
	}
	r := rulesOf(t, l)[0]
	if !reflect.DeepEqual(strs(r["domain_suffix"]), []string{"google.com", "gstatic.com"}) ||
		!reflect.DeepEqual(strs(r["domain"]), []string{"youtube.com"}) ||
		!reflect.DeepEqual(strs(r["ip_cidr"]), []string{"1.1.1.1/32"}) {
		t.Fatalf("rule %v", r)
	}
}

func TestClashProvider(t *testing.T) {
	l, err := Convert([]byte("payload:\n  - '+.netflix.com'\n  - DOMAIN-SUFFIX,nflxvideo.net\n  - '23.246.0.0/18'\n  - 'AND,((DOMAIN,a.com),(NETWORK,UDP))'\n"))
	if err != nil {
		t.Fatal(err)
	}
	if l.Kind != "clash" || l.Rules != 3 || l.Skipped != 1 {
		t.Fatalf("got %+v", l)
	}
}

func TestSingBox(t *testing.T) {
	l, err := Convert([]byte(`{"version":1,"rules":[{"domain":["a.com"]}]}`))
	if err != nil || l.Format != FormatSource || l.Kind != "sing-box" {
		t.Fatalf("%+v %v", l, err)
	}
	l, err = Convert([]byte("SRS\x01rest"))
	if err != nil || l.Format != FormatBinary {
		t.Fatalf("%+v %v", l, err)
	}
	if _, err := Convert([]byte(`{"a":1}`)); err == nil {
		t.Fatal("want error for non rule-set JSON")
	}
	if _, err := Convert([]byte("<html>nope</html>")); err == nil {
		t.Fatal("want error for an HTML page")
	}
}
