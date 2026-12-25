package plugin

import (
	"testing"

	"github.com/stretchr/testify/require"
)

func TestNetworkProxyMode(t *testing.T) {
	require.Equal(t, NetworkProxyInherit, NetworkProxyMode(nil))
	require.Equal(t, NetworkProxyInherit, NetworkProxyMode(&NetworkConfig{}))
	require.Equal(t, NetworkProxyDirect, NetworkProxyMode(&NetworkConfig{Proxy: "Direct"}))
	require.Equal(t, NetworkProxyProxy, NetworkProxyMode(&NetworkConfig{Proxy: " proxy "}))
	require.Equal(t, NetworkProxySmart, NetworkProxyMode(&NetworkConfig{Proxy: "smart"}))
	require.Equal(t, NetworkProxyInherit, NetworkProxyMode(&NetworkConfig{Proxy: "unknown"}))
}

func TestNormalizeNetworkConfig(t *testing.T) {
	require.Nil(t, NormalizeNetworkConfig(nil))
	require.Nil(t, NormalizeNetworkConfig(&NetworkConfig{}))
	require.Nil(t, NormalizeNetworkConfig(&NetworkConfig{Proxy: NetworkProxyInherit}))
	require.Nil(t, NormalizeNetworkConfig(&NetworkConfig{Proxy: "unknown"}))
	require.Equal(t, &NetworkConfig{Proxy: NetworkProxyDirect}, NormalizeNetworkConfig(&NetworkConfig{Proxy: " DIRECT "}))
	require.Equal(t, &NetworkConfig{Proxy: NetworkProxyProxy}, NormalizeNetworkConfig(&NetworkConfig{Proxy: "proxy"}))
	require.Equal(t, &NetworkConfig{Proxy: NetworkProxySmart}, NormalizeNetworkConfig(&NetworkConfig{Proxy: "smart"}))
}
