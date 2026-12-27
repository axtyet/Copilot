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
