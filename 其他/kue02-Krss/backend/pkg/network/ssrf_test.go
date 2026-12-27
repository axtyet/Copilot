package network_test

import (
	"context"
	"errors"
	"net"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/pkg/network"
)

func TestIsBlockedIP_Ranges(t *testing.T) {
	cases := []struct {
		ip      string
		blocked bool
	}{
		{"127.0.0.1", true}, {"::1", true}, {"::ffff:127.0.0.1", true},
		{"10.0.0.1", true}, {"172.16.0.1", true}, {"192.168.1.1", true}, {"fd00::1", true},
		{"169.254.169.254", true}, {"::ffff:169.254.169.254", true},
		{"100.64.0.1", true}, {"198.18.0.1", true}, {"240.0.0.1", true},
		// RFC 5737 文档段与 IPv6 保留段（审查 D P2-1 补齐）。
		{"192.0.2.1", true}, {"198.51.100.1", true}, {"203.0.113.1", true},
		{"2001:db8::1", true}, {"fec0::1", true},
		{"0.0.0.0", true}, {"0.0.0.1", true}, {"224.0.0.1", true},
		{"93.184.216.34", false}, {"100.128.0.1", false}, {"2606:2800:220:1:248:1893:25c8:1946", false},
	}
	for _, c := range cases {
		require.Equalf(t, c.blocked, network.IsBlockedIP(net.ParseIP(c.ip)), "ip=%s", c.ip)
	}
}

func TestCheckHostIPs_BlocksPrivateAndLocalhost(t *testing.T) {
	ctx := context.Background()
	for _, host := range []string{"127.0.0.1", "localhost", "::1", "[::1]", "169.254.169.254", "192.0.2.1", "10.1.2.3"} {
		err := network.CheckHostIPs(ctx, host)
		require.ErrorIsf(t, err, network.ErrSSRFBlocked, "host=%s", host)
	}
	require.NoError(t, network.CheckHostIPs(ctx, "93.184.216.34"))
}

func TestCheckURLHost_RejectsBadSchemeAndLocal(t *testing.T) {
	ctx := context.Background()
	for _, raw := range []string{"file:///etc/passwd", "ftp://example.com/x", "http://127.0.0.1/", "http://localhost:8080/x", "not a url", "https://"} {
		require.ErrorIsf(t, network.CheckURLHost(ctx, raw), network.ErrSSRFBlocked, "url=%s", raw)
	}
}

func TestGuardedDialContext_BlocksLoopbackBeforeConnect(t *testing.T) {
	_, err := network.GuardedDialContext(context.Background(), "tcp", "127.0.0.1:80")
	require.True(t, errors.Is(err, network.ErrSSRFBlocked), "应被 SSRF 守卫拦截: %v", err)
	_, err = network.GuardedDialContext(context.Background(), "tcp", "[::1]:80")
	require.True(t, errors.Is(err, network.ErrSSRFBlocked), "IPv6 回环应被拦截: %v", err)
}
