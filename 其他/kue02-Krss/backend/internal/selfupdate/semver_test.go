package selfupdate_test

import (
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/selfupdate"
)

func TestCompareVersions(t *testing.T) {
	cases := []struct {
		a, b string
		want int
	}{
		{"1.4.6", "1.4.6", 0},
		{"v1.4.6", "1.4.6", 0},
		{"1.5.0", "1.4.6", 1},
		{"1.4.6", "1.5.0", -1},
		// 四段历史版本
		{"1.1.9.1", "1.1.9", 1},
		{"1.1.9.1", "1.1.9.2", -1},
		{"1.1.9.1", "1.1.9.1", 0},
		{"1.10.0", "1.9.9", 1},
		// SemVer 预发布 / 构建元数据
		{"1.4.7-dev.99+abc1234", "1.4.6", 1},
		{"1.4.7-dev.99+abc1234", "1.4.7", -1},
		{"1.4.7", "1.4.7-dev.99", 1},
		{"1.4.7-dev.100", "1.4.7-dev.99", 1},
		{"1.4.7-dev.99", "1.4.7-dev.abc", -1},
		{"1.4.7-dev", "1.4.7-dev.1", -1},
		{"1.4.7-dev.1+aaa", "1.4.7-dev.1+bbb", 0},
		{"1.5.0-dev.1", "1.4.7", 1},
		{"1.4.7-dev.2", "1.4.7-dev.1", 1},
	}
	for _, tc := range cases {
		require.Equal(t, tc.want, selfupdate.CompareVersions(tc.a, tc.b), "CompareVersions(%q, %q)", tc.a, tc.b)
		require.Equal(t, -tc.want, selfupdate.CompareVersions(tc.b, tc.a), "CompareVersions(%q, %q) 反向", tc.b, tc.a)
	}
}

func TestNormalizeVersion(t *testing.T) {
	require.Equal(t, "1.4.6", selfupdate.NormalizeVersion(" v1.4.6 "))
	require.Equal(t, "1.4.7-dev.1+abc", selfupdate.NormalizeVersion("V1.4.7-dev.1+abc"))
	require.Equal(t, "1.4.6", selfupdate.NormalizeVersion("1.4.6"))
}

func TestIsSafeVersion(t *testing.T) {
	require.True(t, selfupdate.IsSafeVersion("1.4.7-dev.123+abc1234"))
	require.False(t, selfupdate.IsSafeVersion(""))
	require.False(t, selfupdate.IsSafeVersion("../evil"))
	require.False(t, selfupdate.IsSafeVersion("1.4.6/../x"))
	require.False(t, selfupdate.IsSafeVersion(".hidden"))
	require.False(t, selfupdate.IsSafeVersion("1.4.6 beta"))
}

func TestManifestValidateAndAssetFor(t *testing.T) {
	sha := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
	m, err := selfupdate.ParseManifest([]byte(`{
		"channel":"dev","version":"1.4.7-dev.9+abc1234","commit":"abc1234",
		"builtAt":"2026-12-25T10:00:00Z","schemaVersion":69,
		"assets":[{"arch":"arm64","name":"krss-1.4.7-dev.9+abc1234-linux-arm64.tar.gz","size":123,"sha256":"` + sha + `"}]
	}`))
	require.NoError(t, err)
	require.Equal(t, "dev", m.Channel)
	require.Equal(t, 69, m.SchemaVersion)

	asset, ok := m.AssetFor("arm64")
	require.True(t, ok)
	require.Equal(t, int64(123), asset.Size)
	_, ok = m.AssetFor("amd64")
	require.False(t, ok)

	// 版本号会当目录名，不允许路径字符
	_, err = selfupdate.ParseManifest([]byte(`{"channel":"dev","version":"../x","assets":[{"arch":"arm64","name":"a.tgz","size":1,"sha256":"` + sha + `"}]}`))
	require.Error(t, err)
	// 非法 channel
	_, err = selfupdate.ParseManifest([]byte(`{"channel":"beta","version":"1.4.7","assets":[{"arch":"arm64","name":"a.tgz","size":1,"sha256":"` + sha + `"}]}`))
	require.Error(t, err)
	// 空资产
	_, err = selfupdate.ParseManifest([]byte(`{"channel":"dev","version":"1.4.7","assets":[]}`))
	require.Error(t, err)
	// sha 长度不对
	_, err = selfupdate.ParseManifest([]byte(`{"channel":"dev","version":"1.4.7","assets":[{"arch":"arm64","name":"a.tgz","size":1,"sha256":"abc"}]}`))
	require.Error(t, err)
}

func TestValidateDownloadURL(t *testing.T) {
	gh := []string{"github.com", "release-assets.githubusercontent.com"}
	require.NoError(t, selfupdate.ValidateDownloadURL("https://github.com/kue02/Krss/releases/download/v1.4.6/a.tgz", gh, false))
	require.NoError(t, selfupdate.ValidateDownloadURL("https://release-assets.githubusercontent.com/x", gh, false))
	require.Error(t, selfupdate.ValidateDownloadURL("http://github.com/a", gh, false), "默认必须 HTTPS")
	require.Error(t, selfupdate.ValidateDownloadURL("https://evil.example.com/a", gh, false))
	require.Error(t, selfupdate.ValidateDownloadURL("file:///etc/passwd", gh, true))

	local := []string{"127.0.0.1"}
	require.NoError(t, selfupdate.ValidateDownloadURL("http://127.0.0.1:18080/dev/a.tgz", local, true))
	require.Error(t, selfupdate.ValidateDownloadURL("http://127.0.0.1:18080/dev/a.tgz", local, false))
	require.Error(t, selfupdate.ValidateDownloadURL("http://127.0.0.2:18080/dev/a.tgz", local, true))
}