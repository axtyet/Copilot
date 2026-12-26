package singbox

import (
	"net"
	"strings"
	"testing"
)

// TestFailedStartRunsThePreviousConfig: a config that passes the check but
// cannot start (its port is taken) leaves the config that ran running,
// rather than no core behind the system proxy. A config that cannot be
// read does not touch the running box; with nothing running before, a
// failed start leaves nothing running.
func TestFailedStartRunsThePreviousConfig(t *testing.T) {
	port := freePort(t)
	taken, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer taken.Close()
	busy := proxyConfig(taken.Addr().(*net.TCPAddr).Port, "DIRECT")

	c := New()
	defer c.Stop()
	if err := c.Start(proxyConfig(port, "DIRECT")); err != nil {
		t.Fatal(err)
	}
	if err := c.Check(busy); err != nil {
		t.Fatalf("the busy config should pass the check: %v", err)
	}
	err = c.Start(busy)
	if err == nil {
		t.Fatal("a config whose port is taken started")
	}
	if !strings.Contains(err.Error(), "sing-box start") || !strings.Contains(err.Error(), "the previous config runs again") {
		t.Errorf("error: %v", err)
	}
	if !c.Running() {
		t.Fatal("no core runs after a failed start")
	}
	listening(t, port)

	running := c.box
	if err := c.Start([]byte(`{"inbounds": [`)); err == nil {
		t.Fatal("an unreadable config started")
	}
	if c.box != running {
		t.Error("an unreadable config restarted the running box")
	}
	listening(t, port)

	c2 := New()
	defer c2.Stop()
	if err := c2.Start(busy); err == nil || strings.Contains(err.Error(), "previous") {
		t.Errorf("first start: %v", err)
	}
	if c2.Running() {
		t.Error("a failed first start left a core running")
	}
}
