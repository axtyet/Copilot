package service_test

import (
	"context"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

func TestSiteCredential_MultipleAccounts(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	settingsRepo := repository.NewSettingsRepository(db)
	cred := service.NewSiteCredentialService(settingsRepo)

	first, err := cred.AddCookie(ctx, "bilibili", "主号", "SESSDATA=one")
	require.NoError(t, err)
	require.True(t, first.Primary)
	require.Equal(t, "SESSDATA=one", cred.GetCookie(ctx, "bilibili"))

	second, err := cred.AddCookie(ctx, "bilibili", "小号", "SESSDATA=two")
	require.NoError(t, err)
	require.True(t, second.Primary)
	require.Equal(t, "SESSDATA=two", cred.GetCookie(ctx, "bilibili"))

	cookies := cred.GetCookies(ctx, "bilibili")
	require.Equal(t, []string{"SESSDATA=two", "SESSDATA=one"}, cookies)

	credential, err := cred.Get(ctx, "bilibili")
	require.NoError(t, err)
	require.True(t, credential.Configured)
	require.Len(t, credential.Accounts, 2)
	require.Equal(t, "小号", credential.Accounts[0].Label)
	require.True(t, credential.Accounts[0].Primary)
	require.False(t, credential.Accounts[1].Primary)

	// 删除主账号 → 主账号顺延到剩下的账号
	require.NoError(t, cred.DeleteCookieAccount(ctx, "bilibili", second.ID))
	require.Equal(t, "SESSDATA=one", cred.GetCookie(ctx, "bilibili"))
	require.Equal(t, []string{"SESSDATA=one"}, cred.GetCookies(ctx, "bilibili"))

	// 删除最后一个账号 → 清空
	require.NoError(t, cred.DeleteCookieAccount(ctx, "bilibili", first.ID))
	require.Empty(t, cred.GetCookie(ctx, "bilibili"))
	require.Empty(t, cred.GetCookies(ctx, "bilibili"))
	settings, err := settingsRepo.Get(ctx, "site.bilibili.cookie")
	require.NoError(t, err)
	require.Nil(t, settings)
}

func TestSiteCredential_DeletePrimaryMirrorsPluginToNextAccount(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	settingsRepo := repository.NewSettingsRepository(db)
	host := &stubPluginHost{values: map[string]string{}}
	writer := &stubPluginWriter{}
	cred := service.NewSiteCredentialService(settingsRepo,
		service.WithSiteCredentialPluginHost(host),
		service.WithSiteCredentialPluginWriter(writer),
	)

	first, err := cred.AddCookie(ctx, "bilibili", "", "SESSDATA=one")
	require.NoError(t, err)
	host.values["bili_cookie"] = "SESSDATA=one"
	second, err := cred.AddCookie(ctx, "bilibili", "", "SESSDATA=two")
	require.NoError(t, err)
	host.values["bili_cookie"] = "SESSDATA=two"

	// 手动保存的账号被插件读到后仍保持系统来源，不会被误标成 plugin。
	accounts := cred.GetCookieAccounts(ctx, "bilibili")
	require.Len(t, accounts, 2)
	require.Empty(t, accounts[0].Source)

	// 删除主账号：插件里镜像的那份 Cookie 改成顺延后的新主账号，避免又被同步回来。
	require.NoError(t, cred.DeleteCookieAccount(ctx, "bilibili", second.ID))
	require.NotEmpty(t, writer.calls)
	mirrored := writer.calls[len(writer.calls)-1]["bili_cookie"]
	require.Equal(t, "SESSDATA=one", mirrored)
	// writer 已把插件设置改成新主账号；同步模拟外部插件设置读回。
	host.values["bili_cookie"] = mirrored
	require.Equal(t, "SESSDATA=one", cred.GetCookie(ctx, "bilibili"))
	require.Equal(t, []string{"SESSDATA=one"}, cred.GetCookies(ctx, "bilibili"))
	require.Equal(t, first.ID, cred.GetCookieAccounts(ctx, "bilibili")[0].ID)
}

func TestSiteCredential_DeleteAccountInvokesFavoritesCleanup(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	settingsRepo := repository.NewSettingsRepository(db)
	var cleaned []string
	cred := service.NewSiteCredentialService(settingsRepo,
		service.WithSiteCredentialAccountRemoved(func(_ context.Context, site, accountID string) error {
			cleaned = append(cleaned, site+":"+accountID)
			return nil
		}),
	)
	first, err := cred.AddCookie(ctx, "bilibili", "主号", "SESSDATA=one")
	require.NoError(t, err)
	second, err := cred.AddCookie(ctx, "bilibili", "小号", "SESSDATA=two")
	require.NoError(t, err)
	require.NoError(t, cred.DeleteCookieAccount(ctx, "bilibili", second.ID))
	require.Equal(t, []string{"bilibili:" + second.ID}, cleaned)

	cleaned = nil
	require.NoError(t, cred.DeleteCookie(ctx, "bilibili"))
	require.Equal(t, []string{"bilibili:" + first.ID}, cleaned)
}
