package profile

import (
	"fmt"
	"slices"
	"strings"
	"testing"
)

const sampleSgmodule = `#!name=AI and work
#!desc=Route AI sites, block trackers, office DNS
#!arguments=region:US

[General]
dns-server = 1.1.1.1
skip-proxy = 192.168.0.0/16

[Rule]
DOMAIN-SUFFIX,openai.com,PROXY
DOMAIN-SUFFIX,anthropic.com,US
DOMAIN,tracker.example,REJECT-TINYGIF
DOMAIN-KEYWORD,adserver,REJECT-DROP
PROCESS-NAME,Slack,DIRECT
RULE-SET,https://lists.example/ai.list,PROXY
USER-AGENT,Instagram*,DIRECT
FINAL,DIRECT

[Host]
router.lan = 192.168.1.1
+.corp.example = server:10.0.0.53
nas.lan = nas.corp.example

[MITM]
hostname = %APPEND% *.example.com

[Script]
fixer = type=http-response,pattern=^https://api.example,script-path=https://x.example/fix.js

[URL Rewrite]
^https://old.example https://new.example 302

[Header Rewrite]
^https://api.example header-add X-Test 1

[Panel]
status = script-name=fixer
`

func TestParseSgmodule(t *testing.T) {
	m, skips, err := ParseModule([]byte(sampleSgmodule))
	if err != nil {
		t.Fatal(err)
	}
	if m.Name != "AI and work" || m.Description != "Route AI sites, block trackers, office DNS" {
		t.Fatalf("meta %+v", m)
	}
	want := []string{
		"DOMAIN-SUFFIX,openai.com,PROXY", // the policy is kept; mapped when used
		"DOMAIN-SUFFIX,anthropic.com,US",
		"DOMAIN,tracker.example,REJECT",
		"DOMAIN-KEYWORD,adserver,REJECT",
		"PROCESS-NAME,Slack,DIRECT",
	}
	if !slices.Equal(m.Rules, want) {
		t.Fatalf("rules %q", m.Rules)
	}
	if fmt.Sprint(m.Hosts) != "map[nas.lan:[nas.corp.example] router.lan:[192.168.1.1]]" {
		t.Fatalf("hosts %v", m.Hosts)
	}
	if len(m.DNSPolicy) != 1 || m.DNSPolicy[0].Server != "10.0.0.53" || !strings.Contains(m.DNSPolicy[0].Match, "corp.example") {
		t.Fatalf("dns %+v", m.DNSPolicy)
	}
	// Every part not taken is listed, with a reason.
	got := map[string]string{}
	for _, s := range skips {
		got[fmt.Sprintf("%s:%d:%d", s.Section, s.Line, s.Lines)] = s.Reason
	}
	for key, reason := range map[string]string{
		"MITM:0:1":           "root certificate",
		"Script:0:1":         "never run",
		"URL Rewrite:0:1":    "MITM",
		"Header Rewrite:0:1": "MITM",
		"Panel:0:1":          "never run",
		"Rule:15:0":          "remote rule list",
		"Rule:16:0":          "MITM",
		"Rule:17:0":          "final rule",
		"General:6:0":        "dns-server",
		"General:7:0":        "skip-proxy",
	} {
		if !strings.Contains(got[key], reason) {
			t.Errorf("skip %s: %q, want it to mention %q (all: %v)", key, got[key], reason, got)
		}
	}
	if len(skips) != 10 {
		t.Errorf("%d skips: %v", len(skips), got)
	}
}

func TestParseLinkerModule(t *testing.T) {
	m, skips, err := ParseModule([]byte(`name: Streaming
description: video sites through Japan
rules:
  - DOMAIN-SUFFIX,netflix.com,JP
  - GEOSITE,youtube,JP
  - MATCH,DIRECT
hosts:
  tv.lan: 192.168.1.50
dns_policy:
  - {match: +.cdn.example, server: 223.5.5.5}
`))
	if err != nil {
		t.Fatal(err)
	}
	if m.Name != "Streaming" || len(m.Rules) != 2 || len(m.Hosts) != 1 || len(m.DNSPolicy) != 1 || len(skips) != 1 || skips[0].Line != 3 {
		t.Fatalf("%+v %+v", m, skips)
	}
}

func TestParseModuleRefusals(t *testing.T) {
	for name, body := range map[string]string{
		"no name":      "[Rule]\nDOMAIN,a.example,DIRECT\n",
		"nothing used": "#!name=x\n[Script]\na = type=cron,script-path=x.js\n",
		"unknown yaml": "name: x\nscripts: [a.js]\n",
		"not a module": "just some text",
	} {
		if _, _, err := ParseModule([]byte(body)); err == nil {
			t.Errorf("%s: accepted", name)
		}
	}
	var b strings.Builder
	b.WriteString("#!name=big\n[Rule]\n")
	for i := 0; i <= MaxModuleRules; i++ {
		fmt.Fprintf(&b, "DOMAIN,h%d.example,DIRECT\n", i)
	}
	if _, _, err := ParseModule([]byte(b.String())); err == nil || !strings.Contains(err.Error(), "at most 5000") {
		t.Fatalf("over the limit: %v", err)
	}
}
