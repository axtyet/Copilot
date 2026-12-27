package config_test

import (
	"krss/backend/internal/config"
	"os"
	"testing"

	"github.com/stretchr/testify/require"
)

func TestLoad(t *testing.T) {
	t.Setenv("KRSS_ADDR", ":9999")
	t.Setenv("KRSS_DATA_DIR", "/tmp/krss")
	t.Setenv("KRSS_LOG_LEVEL", "debug")
	t.Setenv("KRSS_PPROF_ADDR", "127.0.0.1:6060")

	cfg := config.Load()
	require.Equal(t, ":9999", cfg.Addr)
	require.Equal(t, "/tmp/krss", cfg.DataDir)
	require.Contains(t, cfg.DBPath, "/tmp/krss/krss.db")
	require.Equal(t, "debug", cfg.LogLevel)
	require.Equal(t, "127.0.0.1:6060", cfg.PprofAddr)
}

func TestLoad_UpdateEnv(t *testing.T) {
	t.Setenv("KRSS_UPDATE_MODE", "managed")
	t.Setenv("KRSS_UPDATE_BASE_URL", " http://127.0.0.1:18080/ ")
	t.Setenv("KRSS_UPDATE_FEED_URL", " https://example.com/feeds/{channel}.json/ ")

	cfg := config.Load()
	require.Equal(t, "managed", cfg.UpdateMode)
	// 去掉首尾空白与末尾斜杠，拼 {base}/{channel}/manifest.json 时不会出现双斜杠。
	require.Equal(t, "http://127.0.0.1:18080", cfg.UpdateBaseURL)
	require.Equal(t, "https://example.com/feeds/{channel}.json", cfg.UpdateFeedURL)
}

func TestLoad_Defaults(t *testing.T) {
	// Clear env vars
	os.Unsetenv("KRSS_ADDR")
	os.Unsetenv("KRSS_DATA_DIR")
	os.Unsetenv("KRSS_DB_PATH")
	os.Unsetenv("KRSS_LOG_LEVEL")
	os.Unsetenv("KRSS_PPROF_ADDR")
	os.Unsetenv("KRSS_ENABLE_PPROF")

	cfg := config.Load()
	require.Equal(t, ":8090", cfg.Addr)
	require.Equal(t, "data", cfg.DataDir)
	require.Contains(t, cfg.DBPath, "krss.db")
	require.Equal(t, "info", cfg.LogLevel)
	require.Empty(t, cfg.PprofAddr)
}
