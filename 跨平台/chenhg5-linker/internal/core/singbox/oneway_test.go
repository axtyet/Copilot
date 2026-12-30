package singbox

import (
	"context"
	"strings"
	"testing"
)

const oneWayDNS = `"dns":{"servers":[{"type":"fakeip","tag":"f","inet4_range":"198.18.0.0/15","inet6_range":"fc00::/18"}]},`

func oneWayRules(t *testing.T, dns, tun string) (string, bool) {
	t.Helper()
	opts, err := parse(boxContext(context.Background(), nil), []byte(`{`+dns+`"inbounds":[{"type":"tun","address":["172.19.0.1/30"],"auto_route":true,`+tun+`}]}`))
	if err != nil {
		t.Fatal(err)
	}
	w, ok := oneWayOf(opts)
	if !ok {
		return "", false
	}
	rules, err := w.rules()
	if err != nil {
		t.Fatal(err)
	}
	return rules, true
}

func TestOneWayRules(t *testing.T) {
	got, ok := oneWayRules(t, oneWayDNS, `"auto_redirect":true,"include_interface":["br-lan","wlan0"],"auto_redirect_input_mark":"0x4000000","auto_redirect_output_mark":"0x8000000","auto_redirect_reset_mark":"0x10000000"`)
	want := `table inet linker-gateway
delete table inet linker-gateway
table inet linker-gateway {
	chain oneway {
		type filter hook prerouting priority dstnat - 10; policy accept;
		iifname { "br-lan", "wlan0" } meta nfproto ipv4 ip daddr != 198.18.0.0/15 meta l4proto tcp ct state new tcp flags & syn == 0 counter ct mark set ct mark & 0xe3ffffff | 0x08000000
		iifname { "br-lan", "wlan0" } meta nfproto ipv6 ip6 daddr != fc00::/18 meta l4proto tcp ct state new tcp flags & syn == 0 counter ct mark set ct mark & 0xe3ffffff | 0x08000000
	}
	chain keep {
		type nat hook prerouting priority dstnat; policy accept;
		iifname { "br-lan", "wlan0" } meta l4proto tcp ct mark & 0x1c000000 == 0x08000000 dnat ip to ip daddr
		iifname { "br-lan", "wlan0" } meta l4proto tcp ct mark & 0x1c000000 == 0x08000000 dnat ip6 to ip6 daddr
	}
}
`
	if !ok || got != want {
		t.Errorf("got\n%s\nwant\n%s", got, want)
	}
	// A config without marks (an older Linker's) uses sing-tun's own.
	if plain, _ := oneWayRules(t, oneWayDNS, `"auto_redirect":true,"include_interface":["br-lan","wlan0"]`); plain != want {
		t.Errorf("without marks\n%s", plain)
	}
	other, _ := oneWayRules(t, "", `"auto_redirect":true,"include_interface":["lan0"],"auto_redirect_input_mark":1,"auto_redirect_output_mark":2,"auto_redirect_reset_mark":4`)
	if strings.Contains(other, "daddr !=") || !strings.Contains(other, "ct mark & 0xfffffff8 | 0x00000002") || !strings.Contains(other, "ct mark & 0x00000007 == 0x00000002") {
		t.Errorf("no fake IPs, other marks\n%s", other)
	}
}

func TestOneWayOnlyInRouterMode(t *testing.T) {
	for name, tun := range map[string]string{
		"enhanced mode":  `"strict_route":true`,
		"no redirect":    `"include_interface":["lan0"]`,
		"all interfaces": `"auto_redirect":true`,
	} {
		if got, ok := oneWayRules(t, "", tun); ok {
			t.Errorf("%s:\n%s", name, got)
		}
	}
}

// Interface names come from the profile and end up in rules nft runs as
// root.
func TestOneWayRefusesOddInterfaceNames(t *testing.T) {
	for _, n := range []string{"", `a"`, "a\nb", "wlan*", `a\`, "a b", "é"} {
		if got, err := (oneWay{interfaces: []string{"lan0", n}}).rules(); err == nil {
			t.Errorf("%q:\n%s", n, got)
		}
	}
}
