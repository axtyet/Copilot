package service

import (
	"errors"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/config"
)

func TestCheckPluginCompat_MissingFieldsPassThrough(t *testing.T) {
	// 字段缺省 = 声明字段之前的旧插件，不拦截。
	require.NoError(t, checkPluginCompat("", ""))
	require.NoError(t, checkPluginCompat("  ", ""))
}

func TestCheckPluginCompat_RejectsInvalidSemVer(t *testing.T) {
	// 形状非法（v 前缀 / 四段 / 缺段 / 非数字）直接拒收，而不是静默通过或崩在分段比较。
	for _, v := range []string{"v1.4.9", "1.4", "1.4.9.1", "1.4.x", "1.4.9-"} {
		require.ErrorIs(t, checkPluginCompat(v, ""), ErrPluginVersionInvalid, "sdkVersion=%q", v)
		require.ErrorIs(t, checkPluginCompat("", v), ErrPluginVersionInvalid, "minHostVersion=%q", v)
	}
}

func TestCheckPluginCompatibility_VersionInvalidIssue(t *testing.T) {
	compat := CheckPluginCompatibility("1.4", "")
	require.False(t, compat.Compatible)
	require.Len(t, compat.Issues, 1)
	require.Equal(t, PluginCompatVersionInvalid, compat.Issues[0].Code)
	require.Equal(t, "1.4", compat.Issues[0].RequiredVersion)
}

func TestCheckPluginCompat_MinHostVersion(t *testing.T) {
	// 当前宿主版本见 config.AppVersion；低于它才拦，等于/高于放行。
	require.NoError(t, checkPluginCompat("", "0.0.1"))
	require.NoError(t, checkPluginCompat("", config.AppVersion))

	err := checkPluginCompat("", "99.99.99")
	require.ErrorIs(t, err, ErrPluginIncompatibleHost)
	require.Contains(t, err.Error(), "99.99.99")
	require.Contains(t, err.Error(), config.AppVersion)
}

func TestCheckSDKCompat(t *testing.T) {
	host := plugin.SDKVersion
	t.Run("相同版本放行", func(t *testing.T) {
		require.NoError(t, checkSDKCompat(host))
	})
	t.Run("0.x minor 不匹配拦截（双向）", func(t *testing.T) {
		err := checkSDKCompat("0.2.0")
		require.ErrorIs(t, err, ErrPluginIncompatibleSDK)
		require.Contains(t, err.Error(), "minor")
		// 插件基于更旧的 0.0.x 编译，宿主 0.1.x 的 minor 也对不上，同样拦截。
		err = checkSDKCompat("0.0.9")
		require.ErrorIs(t, err, ErrPluginIncompatibleSDK)
		require.Contains(t, err.Error(), "minor")
	})
	t.Run("major 不匹配拦截", func(t *testing.T) {
		err := checkSDKCompat("1.0.0")
		require.ErrorIs(t, err, ErrPluginIncompatibleSDK)
		require.Contains(t, err.Error(), "major")
	})
	t.Run("宿主 SDK 过旧拦截", func(t *testing.T) {
		// 构造一个「宿主版本号上就低于要求」的场景：直接比较 host 常量与更高要求。
		err := checkSDKCompat("9.9.9")
		require.ErrorIs(t, err, ErrPluginIncompatibleSDK)
		require.True(t, errors.Is(err, ErrPluginIncompatibleSDK))
	})
}

func TestCheckPluginCompatibility(t *testing.T) {
	t.Run("空声明与满足要求均为兼容", func(t *testing.T) {
		compat := CheckPluginCompatibility("", "")
		require.True(t, compat.Compatible)
		require.Empty(t, compat.Issues)

		compat = CheckPluginCompatibility(plugin.SDKVersion, config.AppVersion)
		require.True(t, compat.Compatible)
		require.Empty(t, compat.Issues)
	})

	t.Run("SDK 0.x minor 不匹配带结构化原因", func(t *testing.T) {
		compat := CheckPluginCompatibility("0.2.0", "")
		require.False(t, compat.Compatible)
		require.Len(t, compat.Issues, 1)
		require.Equal(t, PluginCompatSDKMinor, compat.Issues[0].Code)
		require.Equal(t, "0.2.0", compat.Issues[0].RequiredVersion)
		require.Equal(t, plugin.SDKVersion, compat.Issues[0].CurrentVersion)
	})

	t.Run("SDK major 不匹配", func(t *testing.T) {
		compat := CheckPluginCompatibility("1.0.0", "")
		require.False(t, compat.Compatible)
		require.Equal(t, PluginCompatSDKMajor, compat.Issues[0].Code)
	})

	t.Run("宿主应用过旧", func(t *testing.T) {
		compat := CheckPluginCompatibility("", "99.99.99")
		require.False(t, compat.Compatible)
		require.Len(t, compat.Issues, 1)
		require.Equal(t, PluginCompatHostTooOld, compat.Issues[0].Code)
		require.Equal(t, "99.99.99", compat.Issues[0].RequiredVersion)
		require.Equal(t, config.AppVersion, compat.Issues[0].CurrentVersion)
	})

	t.Run("SDK 与宿主同时不满足时全部列出", func(t *testing.T) {
		compat := CheckPluginCompatibility("9.9.9", "99.99.99")
		require.False(t, compat.Compatible)
		require.Len(t, compat.Issues, 2)
		require.Equal(t, PluginCompatSDKMajor, compat.Issues[0].Code)
		require.Equal(t, PluginCompatHostTooOld, compat.Issues[1].Code)
	})
}
