package integration

import (
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/route"
)

// A temporary site route through the CLI: explained as temporary, listed,
// extended and ended; the profile never changes.
func TestTemporaryRuleCLI(t *testing.T) {
	h := newHarness(t)
	h.ok(nil, "node", "import", "--text", "socks5://127.0.0.1:1#us-1")
	var before api.Profile
	h.ok(&before, "profile", "get", "--secrets")
	var ch api.Change
	h.ok(&ch, "site", "route", "--domain", "chatgpt.com", "--via", "node:us-1", "--for", "2h")
	if ch.TemporaryRule == nil || ch.SummaryArgs[api.SumArgUntil] == "" || !strings.Contains(ch.Summary, " until ") {
		t.Fatalf("change %+v", ch)
	}
	id := ch.TemporaryRule.ID
	var ex route.Explanation
	h.ok(&ex, "route", "explain", "--host", "chatgpt.com")
	if ex.Layer != id || ex.Node != "us-1" || ex.RuleIndex != nil {
		t.Fatalf("explain %+v", ex)
	}
	var list api.TempRules
	h.ok(&list, "temp", "list")
	if len(list.Rules) != 1 || list.Rules[0].ID != id || list.Rules[0].Subject != "site:chatgpt.com" {
		t.Fatalf("list %+v", list)
	}
	h.ok(&ch, "temp", "extend", "--id", id, "--for", "5h")
	if ch.SummaryCode != api.SumTempExtended {
		t.Fatalf("extend %+v", ch)
	}
	// rule add --ttl, and what cannot be temporary.
	h.ok(nil, "rule", "add", "--rule", "DOMAIN-SUFFIX,example.net,DIRECT", "--ttl", "30m")
	if code, _, _ := h.run("site", "route", "--final", "--via", "direct", "--for", "1h"); code == 0 {
		t.Fatal("a temporary final rule was accepted")
	}
	h.ok(nil, "temp", "remove", "--id", id)
	h.ok(&list, "temp", "list")
	if len(list.Rules) != 1 || list.Rules[0].Subject != "rule:DOMAIN-SUFFIX,example.net" {
		t.Fatalf("after remove %+v", list)
	}
	var after api.Profile
	h.ok(&after, "profile", "get", "--secrets")
	if after.YAML != before.YAML {
		t.Fatal("temporary rules changed the profile")
	}
}
