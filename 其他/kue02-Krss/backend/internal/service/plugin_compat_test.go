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


func TestSDKMinCompatibleVersionBaseline(t *testing.T) {
	// 兼容窗口基线必须等于已发布官方插件历史最低 sdkVersion（0.1.3），
	// 不能因新 SDK 版本提前抬高，否则旧插件会被误判不兼容；调整基线需先评估存量插件。
	require.Equal(t, "0.1.3", plugin.SDKMinCompatibleVersion)
}

func TestCheckSDKCompat(t *testing.T) {
	host := plugin.SDKVersion
	t.Run("相同版本放行", func(t *testing.T) {
		require.NoError(t, checkSDKCompat(host))
	})
	t.Run("0.x 兼容窗口内放行", func(t *testing.T) {
		// 基线、历史官方插件声明与当前宿主版本都兼容。
		require.NoError(t, checkSDKCompat(plugin.SDKMinCompatibleVersion))
		require.NoError(t, checkSDKCompat("0.1.3"))
		require.NoError(t, checkSDKCompat("0.1.7"))
		require.NoError(t, checkSDKCompat(plugin.SDKVersion))
	})
	t.Run("低于基线的 0.x 按 minor 拦截", func(t *testing.T) {
		err := checkSDKCompat("0.1.2")
		require.ErrorIs(t, err, ErrPluginIncompatibleSDK)
		require.Contains(t, err.Error(), "minor")
		// 插件基于更旧的 0.0.x 编译，同样低于基线，拦截。
		err = checkSDKCompat("0.0.9")
		require.ErrorIs(t, err, ErrPluginIncompatibleSDK)
		require.Contains(t, err.Error(), "minor")
	})
	t.Run("要求版本高于宿主按 too_old 拦截", func(t *testing.T) {
		err := checkSDKCompat("0.1.9")
		require.ErrorIs(t, err, ErrPluginIncompatibleSDK)
		require.True(t, errors.Is(err, ErrPluginIncompatibleSDK))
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

	t.Run("SDK 0.x 兼容窗口内放行", func(t *testing.T) {
		compat := CheckPluginCompatibility(plugin.SDKMinCompatibleVersion, "")
		require.True(t, compat.Compatible)
		require.Empty(t, compat.Issues)

		compat = CheckPluginCompatibility("0.1.3", "")
		require.True(t, compat.Compatible)
		require.Empty(t, compat.Issues)

		compat = CheckPluginCompatibility("0.1.7", "")
		require.True(t, compat.Compatible)
		require.Empty(t, compat.Issues)
	})

	t.Run("SDK 低于基线带结构化原因", func(t *testing.T) {
		compat := CheckPluginCompatibility("0.1.2", "")
		require.False(t, compat.Compatible)
		require.Len(t, compat.Issues, 1)
		require.Equal(t, PluginCompatSDKMinor, compat.Issues[0].Code)
		require.Equal(t, "0.1.2", compat.Issues[0].RequiredVersion)
		require.Equal(t, plugin.SDKVersion, compat.Issues[0].CurrentVersion)
	})

	t.Run("SDK 要求版本高于宿主", func(t *testing.T) {
		compat := CheckPluginCompatibility("0.1.9", "")
		require.False(t, compat.Compatible)
		require.Len(t, compat.Issues, 1)
		require.Equal(t, PluginCompatSDKTooOld, compat.Issues[0].Code)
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
