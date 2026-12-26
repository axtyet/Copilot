package profile

import (
	"encoding"
	"reflect"
	"strings"
	"testing"

	"gopkg.in/yaml.v3"
)

// newerProfile is a profile a newer Linker might write: every section has
// a key this version does not know.
const newerProfile = `mode: rule
future_top: 1
dns:
  remote: [https://1.1.1.1/dns-query]
  future_dns: {a: 1}
  policy:
    - {match: example.com, server: https://9.9.9.9/dns-query, future_policy: x}
proxies:
  - name: hk
    type: trojan
    server: hk.example.com
    port: 443
    password: secret
    future_node: [1, 2]
    tls:
      sni: hk.example.com
      future_tls: true
      reality: {public_key: pk, short_id: ab, future_reality: 1}
  - uri: trojan://secret@jp.example.com:443#jp
    future_uri: kept
subscriptions:
  - name: sub
    url: https://example.com/sub
    future_sub: 3
    rename:
      - {pattern: a, replace: b, future_rename: 1}
groups:
  - name: Proxy
    type: select
    members: [hk, jp]
    future_group: {deep: {deeper: 1}}
rule_sets:
  - {name: rs, url: https://example.com/rs.yaml, format: list, future_ruleset: 1}
rules:
  - MATCH,Proxy
listeners:
  - name: extra
    listen: 127.0.0.1:7900
    policy: Proxy
    future_listener: 1
network_policies:
  - name: office
    match: {ssid: [Office], future_match: 1}
    mode: direct
    future_netpolicy: 1
overrides:
  - name: mine
    future_override: 1
    rules: {prepend: ["DOMAIN,a.example.com,DIRECT"], future_rules: 1}
`

// TestKeepsKeysFromANewerLinker: loading and saving a profile keeps every
// key this version does not know, at every level, so an older Linker (two
// computers on one profile, a backup restored, going back a version) does
// not lose a newer one's settings.
func TestKeepsKeysFromANewerLinker(t *testing.T) {
	p, err := Parse([]byte(newerProfile))
	if err != nil {
		t.Fatal(err)
	}
	out, err := p.Clone().Marshal()
	if err != nil {
		t.Fatal(err)
	}
	for _, key := range []string{"future_top", "future_dns", "future_policy", "future_node", "future_tls", "future_reality",
		"future_uri", "future_sub", "future_rename", "future_group", "deeper", "future_ruleset", "future_listener",
		"future_match", "future_netpolicy", "future_override", "future_rules"} {
		if !strings.Contains(string(out), key+":") {
			t.Errorf("%s was dropped:\n%s", key, out)
		}
	}
	// What this version knows is read as before.
	if p.Proxies[0].Server != "hk.example.com" || p.Proxies[0].TLS.Reality.ShortID != "ab" || p.Proxies[1].URI == "" ||
		p.Groups[0].Name != "Proxy" || p.Subscriptions[0].URL != "https://example.com/sub" {
		t.Errorf("known fields: %+v", p)
	}
	again, err := Parse(out)
	if err != nil {
		t.Fatal(err)
	}
	if out2, _ := again.Marshal(); string(out2) != string(out) {
		t.Errorf("a second save differs:\n%s\n---\n%s", out, out2)
	}
}

// TestAProfileWithoutUnknownKeysIsUnchanged: the kept keys add nothing to
// a profile this version wrote.
func TestAProfileWithoutUnknownKeysIsUnchanged(t *testing.T) {
	p, err := Parse([]byte("mode: rule\nproxies:\n  - {name: a, type: socks, server: 127.0.0.1, port: 1080, tls: {sni: a}}\nrules: [MATCH,DIRECT]\n"))
	if err != nil {
		t.Fatal(err)
	}
	out, _ := p.Marshal()
	if strings.Contains(string(out), "{}") || strings.Contains(string(out), "unknown") {
		t.Errorf("%s", out)
	}
}

// TestEveryProfileTypeKeepsUnknownKeys: each struct a profile is written
// with has an inline map for keys it does not know (Unknown; Extra on
// Profile), or writes itself (ProxyEntry, which keeps them in its own
// MarshalYAML) or is a text value. A new type added to the profile
// without one would drop a newer Linker's keys.
func TestEveryProfileTypeKeepsUnknownKeys(t *testing.T) {
	marshaler := reflect.TypeOf((*yaml.Marshaler)(nil)).Elem()
	text := reflect.TypeOf((*encoding.TextMarshaler)(nil)).Elem()
	seen := map[reflect.Type]bool{}
	var walk func(tp reflect.Type, path string)
	walk = func(tp reflect.Type, path string) {
		for tp.Kind() == reflect.Pointer || tp.Kind() == reflect.Slice || tp.Kind() == reflect.Map || tp.Kind() == reflect.Array {
			tp = tp.Elem()
		}
		if tp.Kind() != reflect.Struct || seen[tp] || tp.Implements(text) || reflect.PointerTo(tp).Implements(text) {
			return
		}
		seen[tp] = true
		inline := tp.Implements(marshaler)
		for i := 0; i < tp.NumField(); i++ {
			f := tp.Field(i)
			tag := f.Tag.Get("yaml")
			if tag == "-" || !f.IsExported() {
				continue
			}
			if strings.Contains(tag, ",inline") && f.Type.Kind() == reflect.Map {
				inline = true
			}
			if strings.Contains(tag, ",inline") && f.Type.Kind() == reflect.Struct {
				// An inlined struct's keys are its parent's (and YAML
				// ignores an inline map inside it): walk what it holds.
				seen[f.Type] = true
				for j := 0; j < f.Type.NumField(); j++ {
					if g := f.Type.Field(j); g.IsExported() && g.Tag.Get("yaml") != "-" {
						walk(g.Type, path+"."+f.Name+"."+g.Name)
					}
				}
				continue
			}
			walk(f.Type, path+"."+f.Name)
		}
		if !inline {
			t.Errorf("%s (%s) has no inline map for unknown keys", tp, path)
		}
	}
	walk(reflect.TypeOf(Profile{}), "Profile")
	if len(seen) < 20 {
		t.Errorf("walked only %d types", len(seen))
	}
}

// TestUnknownKeysNamesEachPlace: the keys a part holds, by path, for
// input that must be exact.
func TestUnknownKeysNamesEachPlace(t *testing.T) {
	p, err := Parse([]byte(newerProfile))
	if err != nil {
		t.Fatal(err)
	}
	got := strings.Join(UnknownKeys(p.Overrides[0]), " ")
	if got != "future_override rules.future_rules" {
		t.Errorf("override: %q", got)
	}
	all := strings.Join(UnknownKeys(p), " ")
	for _, want := range []string{"future_top", "dns.future_dns", "dns.policy.future_policy", "proxies.future_node", "proxies.tls.reality.future_reality", "groups.future_group"} {
		if !strings.Contains(" "+all+" ", " "+want+" ") {
			t.Errorf("%s missing from %q", want, all)
		}
	}
	if keys := UnknownKeys(&Profile{}); len(keys) != 0 {
		t.Errorf("empty profile: %v", keys)
	}
}

// TestAModuleWithAMisspeltKeyIsRefused: modules are read strictly, also
// inside dns_policy, whose entries keep unknown keys in a profile.
func TestAModuleWithAMisspeltKeyIsRefused(t *testing.T) {
	_, _, err := parseLinkerModule([]byte("name: m\ndns_policy:\n  - {match: a.example.com, servr: https://9.9.9.9/dns-query}\n"))
	if err == nil || !strings.Contains(err.Error(), "dns_policy.servr") {
		t.Errorf("%v", err)
	}
}
