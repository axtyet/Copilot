package service_test

import (
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/service"
)

// TestRemoteAccessFromEnv 包装进程远程访问标记判定：仅 "1"（去空白后）命中，其余取值一律 false。
func TestRemoteAccessFromEnv(t *testing.T) {
	cases := map[string]bool{
		"1":    true,
		" 1 ":  true,
		"0":    false,
		"":     false,
		"true": false,
		"yes":  false,
	}
	for value, want := range cases {
		t.Setenv("KRSS_PLUGIN_REMOTE_ACCESS", value)
		require.Equal(t, want, service.RemoteAccessFromEnvForTest(), "env=%q", value)
	}
}
