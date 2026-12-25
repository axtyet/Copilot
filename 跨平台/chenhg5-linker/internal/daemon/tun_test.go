package daemon

import (
	"errors"
	"testing"
)

func TestDNSPortBusy(t *testing.T) {
	busy := errors.New("reload: sing-box start: start inbound: start inbound/direct[dns-in]: listen udp 127.0.0.1:53: bind: address already in use")
	if !dnsPortBusy(busy) {
		t.Fatal("port 53 in use not recognised")
	}
	if dnsPortBusy(errors.New("listen tcp 127.0.0.1:9090: bind: address already in use")) {
		t.Fatal("another port taken for port 53")
	}
}
