package cli

import (
	stdbytes "bytes"
	"fmt"
	"strings"
	"testing"

	"github.com/chenhg5/linker/internal/api"
	"github.com/chenhg5/linker/internal/profile"
)

// netpolicy set --host: name=address[,address] or name=domain; a name given
// twice gets both; anything else is a usage error (#607).
func TestPolicyHosts(t *testing.T) {
	got, err := policyHosts([]string{"bi.example.com=192.168.68.33", " +.internal.example.com = 10.0.0.1, 10.0.0.2 ", "bi.example.com=192.168.68.34", "old.lan=new.lan"})
	if err != nil {
		t.Fatal(err)
	}
	if fmt.Sprint(got) != "map[+.internal.example.com:[10.0.0.1 10.0.0.2] bi.example.com:[192.168.68.33 192.168.68.34] old.lan:[new.lan]]" {
		t.Fatalf("got %v", got)
	}
	if h, err := policyHosts(nil); err != nil || h != nil {
		t.Fatalf("no hosts: %v %v", h, err)
	}
	for _, bad := range []string{"bi.example.com", "=10.0.0.1", "bi.example.com=", "bi.example.com=,"} {
		if _, err := policyHosts([]string{bad}); err == nil || err.(*api.Error).Code != api.CodeBadRequest {
			t.Errorf("%q: %v", bad, err)
		}
	}
}

func TestNetworkShowHumanHosts(t *testing.T) {
	for _, c := range commands {
		if c.Noun != "network" || c.Verb != "show" {
			continue
		}
		var out stdbytes.Buffer
		c.Human(&out, api.Network{Known: false, Policy: "Office", Policies: []profile.NetworkPolicy{{Name: "Office", Mode: "rule", Hosts: map[string]profile.HostValue{"bi.example.com": {"192.168.68.33"}, "+.internal.example.com": {"10.0.0.1", "10.0.0.2"}}}}})
		if got := out.String(); !strings.Contains(got, "* Office") || !strings.Contains(got, "mode rule, host +.internal.example.com = 10.0.0.1,10.0.0.2, host bi.example.com = 192.168.68.33") {
			t.Fatalf("%s", got)
		}
		return
	}
	t.Fatal("network show missing")
}
