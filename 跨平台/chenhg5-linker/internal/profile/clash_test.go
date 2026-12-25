package profile

import (
	"strings"
	"testing"
)

func TestClashLogicalRules(t *testing.T) {
	y := []byte(`
proxies:
  - {name: a, type: ss, server: 1.2.3.4, port: 8388, cipher: aes-128-gcm, password: x}
rules:
  - AND,((DOMAIN-SUFFIX,example.com),(NETWORK,UDP)),REJECT
  - NOT,((RULE-SET,gone)),DIRECT
  - MATCH,a
`)
	p, warns, err := FromClash(y)
	if err != nil {
		t.Fatal(err)
	}
	if len(p.Rules) != 2 || !strings.HasPrefix(p.Rules[0], "AND,") {
		t.Fatalf("rules %v", p.Rules)
	}
	if len(warns) != 1 || !strings.Contains(warns[0].Reason, `"gone"`) {
		t.Fatalf("warnings %+v", warns)
	}
}
