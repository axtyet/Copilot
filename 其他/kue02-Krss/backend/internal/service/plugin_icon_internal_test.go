package service

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/require"
)

func TestPluginIconExternalURL_AcceptsHTTPS(t *testing.T) {
	cases := []string{
		"https://raw.githubusercontent.com/kue02/krss-plugins/main/plugins/bark/icon.svg",
		"https://example.com/icons/logo.png?x=1&y=2",
		"https://EXAMPLE.com/a/b.webp",
	}
	for _, raw := range cases {
		u, ok := pluginIconExternalURL(raw)
		require.True(t, ok, "raw=%q", raw)
		require.NotEmpty(t, u)
	}
}

func TestPluginIconExternalURL_RejectsNonHTTPSAndIllegal(t *testing.T) {
	for _, raw := range []string{
		"http://example.com/icon.svg",          // http
		"data:image/png;base64,AAAA",          // data
		"file:///etc/passwd",                  // file
		"javascript:alert(1)",                  // javascript
		"ftp://example.com/icon.svg",           // ftp
		"https://user:pass@example.com/icon.svg", // userinfo
		"https://example.com/icon with space.svg", // 空白
		"https://example.com/icon\t.svg",
		"https://",            // 空 host
		"https:///icon.svg",   // 空 host
		"",
		"not-a-url",
		"https://exa mple.com",
	} {
		_, ok := pluginIconExternalURL(raw)
		require.False(t, ok, "raw=%q 应被拒绝", raw)
	}
}

func TestPluginIconAssetPath_BundledFile(t *testing.T) {
	dir := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(dir, "icon.svg"), []byte("<svg/>"), 0o644))

	path, err := pluginIconAssetPath(dir, "icon.svg")
	require.NoError(t, err)
	require.FileExists(t, path)
}

func TestPluginIconAssetPath_RejectsIllegal(t *testing.T) {
	dir := t.TempDir()
	require.NoError(t, os.WriteFile(filepath.Join(dir, "other.png"), []byte("x"), 0o644))
	for _, raw := range []string{
		"../x.svg",
		"/etc/passwd",
		"missing.svg",
		"icon.txt",
		"https://example.com/icon.svg",
		"",
	} {
		_, err := pluginIconAssetPath(dir, raw)
		require.Error(t, err, "raw=%q 应被拒绝", raw)
	}
}
