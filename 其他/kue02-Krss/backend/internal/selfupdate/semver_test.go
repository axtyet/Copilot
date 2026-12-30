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
		// 预发布数字段按数值比较：dev.9 < dev.10；稳定版 > 预发布；dev.53 < dev.54。
		{"1.4.9-dev.9", "1.4.9-dev.10", -1},
		{"1.4.9-dev.53", "1.4.9-dev.54", -1},
		{"1.4.9-dev.54", "1.4.9", -1},
		{"1.4.9", "1.4.9-dev.54", 1},
		// 预发布段数少的更小；构建元数据忽略。
		{"1.0.0-alpha", "1.0.0-alpha.1", -1},
		{"1.0.0+build.1", "1.0.0", 0},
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

func TestIsPrerelease(t *testing.T) {
	cases := []struct {
		tag  string
		want bool
	}{
		{"1.4.8-dev.46+def", true},
		{"1.5.0-alpha.1", true},
		{"1.0.0-RC.1", true},
		// 大写 V 前缀与非语义化 dash tag，口径与脚本 update-feed.py 的 is_prerelease 对齐。
		{"V1.0.0-alpha.1", true},
		{"release-1.0", true},
		{"v1.0.0", false},
		{"1.1.9.1", false},
		// '-' 只出现在构建元数据里：不算预发布。
		{"1.0.0+build-1", false},
		{"1.0.0+build-123", false},
		{"", false},
		// '-' 后无后缀：不算预发布。
		{"1.0.0-", false},
		// 怪输入：开头多 v/V 前缀（NormalizeVersion 先剥 v 再剥 V），口径与脚本 update-feed.py 对齐。
		{"vv1.0.0", false},
		{"vv1.0.0-alpha.1", true},
		{"VV1.0.0-alpha.1", true},
		{"Vv1.0.0", false},
		{"vvv1.0.0-alpha.1", true},
		{"vV1.0.0-alpha.1", true},
		{"Vv1.0.0-alpha.1", true},
	}
	for _, tc := range cases {
		require.Equal(t, tc.want, selfupdate.IsPrerelease(tc.tag), "IsPrerelease(%q)", tc.tag)
	}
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
