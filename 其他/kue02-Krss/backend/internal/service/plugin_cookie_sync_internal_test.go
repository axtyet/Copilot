package service

import (
	"context"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
)

func TestSyncSiteCredentialFromPluginValues(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	settingsRepo := repository.NewSettingsRepository(db)

	// 插件扫码登录写入 Cookie → 同步到统一站点键
	syncSiteCredentialFromPluginValues(ctx, settingsRepo, "zhihucomments", map[string]string{
		"zhihu_cookie": " z_c0=scanned ",
		"other":        "ignored",
	})
	setting, err := settingsRepo.Get(ctx, "site.zhihu.cookie")
	require.NoError(t, err)
	require.NotNil(t, setting)
	require.Equal(t, "z_c0=scanned", setting.Value)

	// 掩码值说明用户没改 Cookie，不能拿它覆盖真值
	syncSiteCredentialFromPluginValues(ctx, settingsRepo, "zhihucomments", map[string]string{
		"zhihu_cookie": "••••••••",
	})
	setting, err = settingsRepo.Get(ctx, "site.zhihu.cookie")
	require.NoError(t, err)
	require.NotNil(t, setting)
	require.Equal(t, "z_c0=scanned", setting.Value)

	// 插件里清空 Cookie → 只清插件自己，绝不删除系统级凭证（系统级一对多，插件可能一对一）
	syncSiteCredentialFromPluginValues(ctx, settingsRepo, "zhihucomments", map[string]string{
		"zhihu_cookie": "",
	})
	setting, err = settingsRepo.Get(ctx, "site.zhihu.cookie")
	require.NoError(t, err)
	require.NotNil(t, setting)
	require.Equal(t, "z_c0=scanned", setting.Value)

	// 没有系统级凭证时清空也不会凭空新建空值
	require.NoError(t, settingsRepo.Delete(ctx, "site.zhihu.cookie"))
	syncSiteCredentialFromPluginValues(ctx, settingsRepo, "zhihucomments", map[string]string{
		"zhihu_cookie": "",
	})
	setting, err = settingsRepo.Get(ctx, "site.zhihu.cookie")
	require.NoError(t, err)
	require.Nil(t, setting)
}
