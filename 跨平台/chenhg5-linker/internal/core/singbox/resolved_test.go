package singbox

import (
	"context"
	"errors"
	"net/netip"
	"slices"
	"strings"
	"testing"
	"time"
)

func TestLANOnlyTUN(t *testing.T) {
	for _, c := range []struct{ name, inbounds, want string }{
		{"router mode", `{"type":"tun","address":["172.19.0.1/30","fdfe:dcba:9876::1/126"],"auto_route":true,"auto_redirect":true,"include_interface":["lan0"]}`, "172.19.0.1"},
		{"enhanced mode takes this computer's traffic", `{"type":"tun","address":["172.19.0.1/30"],"auto_route":true}`, ""},
		{"no TUN", `{"type":"mixed","listen":"127.0.0.1","listen_port":7890}`, ""},
	} {
		opts, err := parse(boxContext(context.Background(), nil), []byte(`{"inbounds":[`+c.inbounds+`]}`))
		if err != nil {
			t.Fatal(err)
		}
		got := ""
		if a := lanOnlyTUN(opts); a.IsValid() {
			got = a.String()
		}
		if got != c.want {
			t.Errorf("%s: %q, want %q", c.name, got, c.want)
		}
	}
}

// The settings are taken back only once the last of them is made: before
// that, sing-tun would set them again.
func TestKeepHostDNS(t *testing.T) {
	answers := []string{
		"",                                  // resolved is still starting
		"Link 3 (tun0):\n",                  // nothing set yet
		"Link 3 (tun0): 172.19.0.22\n",      // another server
		"Link 3 (tun0): 172.19.0.2 fd::2\n", // set
	}
	var ran []string
	run := func(_ context.Context, args ...string) (string, error) {
		ran = append(ran, strings.Join(args, " "))
		if args[0] != "dns" {
			return "", nil
		}
		out := answers[0]
		answers = answers[1:]
		if out == "" {
			return "", errors.New("not running")
		}
		return out, nil
	}
	up := 0
	iface := func(a netip.Addr) string {
		if up++; up == 1 {
			return ""
		}
		return "tun0"
	}
	if !keepHostDNS(context.Background(), run, netip.MustParseAddr("172.19.0.1"), iface) {
		t.Fatal("gave up")
	}
	want := []string{"dns tun0", "dns tun0", "dns tun0", "dns tun0", "revert tun0", "flush-caches"}
	if !slices.Equal(ran, want) {
		t.Errorf("ran %q, want %q", ran, want)
	}
}

func TestKeepHostDNSEndsWithTheBox(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan bool)
	go func() {
		done <- keepHostDNS(ctx, func(context.Context, ...string) (string, error) { return "", errors.New("no resolved") },
			netip.MustParseAddr("172.19.0.1"), func(netip.Addr) string { return "tun0" })
	}()
	cancel()
	select {
	case ok := <-done:
		if ok {
			t.Error("says it is done")
		}
	case <-time.After(5 * time.Second):
		t.Fatal("still running")
	}
}
