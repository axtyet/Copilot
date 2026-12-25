package daemon

import (
	"testing"

	"github.com/chenhg5/linker/internal/api"
)

func TestDelayReason(t *testing.T) {
	for msg, want := range map[string]string{
		"context deadline exceeded":                         api.ReasonDelayTimeout,
		"dial tcp 10.0.0.1:443: i/o timeout":                api.ReasonDelayTimeout,
		"dial tcp 127.0.0.1:1: connect: connection refused": api.ReasonDelayRefused,
		"dial tcp 10.0.0.1:443: connectex: No connection could be made because the target machine actively refused it.": api.ReasonDelayRefused,
		"lookup hk.example.invalid: no such host":                                          api.ReasonDelayDNS,
		"lookup hk.example.com on 192.168.1.1:53: read udp: i/o timeout":                   api.ReasonDelayDNS,
		"tls: failed to verify certificate: x509: certificate signed by unknown authority": api.ReasonDelayTLS,
		"remote error: tls: handshake failure":                                             api.ReasonDelayTLS,
		"EOF":                                                                              api.ReasonDelayClosed,
		"read tcp 127.0.0.1:5000->127.0.0.1:1080: read: connection reset by peer":          api.ReasonDelayClosed,
		"not found":             api.ReasonDelayFailed,
		"unexpected status 503": api.ReasonDelayFailed,
	} {
		if got := delayReason(msg); got != want {
			t.Errorf("%q: %s, want %s", msg, got, want)
		}
	}
}
