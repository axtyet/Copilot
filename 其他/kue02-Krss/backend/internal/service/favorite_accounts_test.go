package service_test

import (
	"context"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

func newFavoriteAccountService(t *testing.T) (service.FavoriteService, repository.SettingsRepository, service.SiteCredentialService) {
	t.Helper()
	db := testutil.NewTestDB(t)
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	creds := service.NewSiteCredentialService(settingsRepo)
	return service.NewFavoriteService(favRepo, settingsRepo, creds, nil), settingsRepo, creds
}

// TestFavoriteAccounts_SaveDedupeAndPrimary 收藏账号模型：同值去重；新保存的账号成为主账号；
// 保存时同步把 cookie 写进统一凭证层（共享给插件/播放器）；主账号标记只在收藏模型内。
func TestFavoriteAccounts_SaveDedupeAndPrimary(t *testing.T) {
	ctx := context.Background()
	fav, _, creds := newFavoriteAccountService(t)

	first, err := fav.SaveSiteCookie(ctx, "bilibili", "主号", "SESSDATA=one")
	require.NoError(t, err)
	require.True(t, first.Primary)

	second, err := fav.SaveSiteCookie(ctx, "bilibili", "小号", "SESSDATA=two")
	require.NoError(t, err)
	require.True(t, second.Primary)
	require.NotEqual(t, first.ID, second.ID)

	view, err := fav.GetCredentialView(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, view.Accounts, 2)
	require.Equal(t, second.ID, view.Accounts[0].ID, "主账号排在最前")
	require.True(t, view.Accounts[0].Primary)
	require.False(t, view.Accounts[1].Primary)

	// 同值再加只去重，不新增账号。
	again, err := fav.SaveSiteCookie(ctx, "bilibili", "", "SESSDATA=two")
	require.NoError(t, err)
	require.Equal(t, second.ID, again.ID)
	view, err = fav.GetCredentialView(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, view.Accounts, 2)

	// 统一凭证层共享 cookie（最新保存值），不带账号列表/主账号语义。
	require.Equal(t, "SESSDATA=two", creds.GetCookie(ctx, "bilibili"))
}

// TestFavoriteAccounts_DeletePrimaryDoesNotFlipOtherSite 删账号只在同站点内顺延主账号，
// 不能把其它站点账号的 primary 标记翻过来。
func TestFavoriteAccounts_DeletePrimaryDoesNotFlipOtherSite(t *testing.T) {
	ctx := context.Background()
	fav, _, _ := newFavoriteAccountService(t)

	_, err := fav.SaveSiteCookie(ctx, "zhihu", "知乎号", "z_c0=zhihu")
	require.NoError(t, err)
	bilibili, err := fav.SaveSiteCookie(ctx, "bilibili", "B站号", "SESSDATA=bili")
	require.NoError(t, err)
	require.True(t, bilibili.Primary)

	zhihuView, err := fav.GetCredentialView(ctx, "zhihu")
	require.NoError(t, err)
	require.NoError(t, fav.DeleteSiteCookieAccount(ctx, "zhihu", zhihuView.Accounts[0].ID))

	view, err := fav.GetCredentialView(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, view.Accounts, 1)
	require.True(t, view.Accounts[0].Primary)
}

// TestFavoriteAccounts_DeleteFallsBackPrimaryAndKeepsUnified 删账号：默认账号顺延到同站点下一个，
// 共享 cookie 跟随新默认账号；删掉最后一个账号后共享 cookie 清空。
func TestFavoriteAccounts_DeleteFallsBackPrimaryAndKeepsUnified(t *testing.T) {
	ctx := context.Background()
	fav, _, creds := newFavoriteAccountService(t)

	first, err := fav.SaveSiteCookie(ctx, "bilibili", "主号", "SESSDATA=one")
	require.NoError(t, err)
	second, err := fav.SaveSiteCookie(ctx, "bilibili", "小号", "SESSDATA=two")
	require.NoError(t, err)

	require.NoError(t, fav.DeleteSiteCookieAccount(ctx, "bilibili", second.ID))

	view, err := fav.GetCredentialView(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, view.Accounts, 1)
	require.Equal(t, first.ID, view.Accounts[0].ID, "主账号顺延到剩下的账号")
	require.True(t, view.Accounts[0].Primary)

	// 共享 cookie 跟随新默认账号，评论插件/播放器/收藏同步拿到的是同一个登录态。
	require.Equal(t, "SESSDATA=one", creds.GetCookie(ctx, "bilibili"))

	// 删掉最后一个账号 → 账号清空、共享 cookie 一并清空。
	require.NoError(t, fav.DeleteSiteCookieAccount(ctx, "bilibili", first.ID))
	view, err = fav.GetCredentialView(ctx, "bilibili")
	require.NoError(t, err)
	require.Empty(t, view.Accounts)
	require.Empty(t, creds.GetCookie(ctx, "bilibili"))
}

// TestFavoriteAccounts_SetPrimarySyncsSharedCookie 切换默认账号后共享 cookie 立刻跟随；
// 其它站点的默认账号与共享 cookie 不受影响。
func TestFavoriteAccounts_SetPrimarySyncsSharedCookie(t *testing.T) {
	ctx := context.Background()
	fav, _, creds := newFavoriteAccountService(t)

	first, err := fav.SaveSiteCookie(ctx, "bilibili", "主号", "SESSDATA=one")
	require.NoError(t, err)
	second, err := fav.SaveSiteCookie(ctx, "bilibili", "小号", "SESSDATA=two")
	require.NoError(t, err)
	zhihu, err := fav.SaveSiteCookie(ctx, "zhihu", "知乎号", "z_c0=zhihu")
	require.NoError(t, err)
	require.True(t, zhihu.Primary)

	require.NoError(t, fav.SetPrimaryCredentialAccount(ctx, "bilibili", first.ID))
	view, err := fav.GetCredentialView(ctx, "bilibili")
	require.NoError(t, err)
	require.Equal(t, first.ID, view.Accounts[0].ID)
	require.True(t, view.Accounts[0].Primary)
	require.False(t, view.Accounts[1].Primary)
	require.Equal(t, second.ID, view.Accounts[1].ID)
	require.Equal(t, "SESSDATA=one", creds.GetCookie(ctx, "bilibili"))

	// 其它站点默认账号不受影响。
	zhihuView, err := fav.GetCredentialView(ctx, "zhihu")
	require.NoError(t, err)
	require.Len(t, zhihuView.Accounts, 1)
	require.True(t, zhihuView.Accounts[0].Primary)
	require.Equal(t, "z_c0=zhihu", creds.GetCookie(ctx, "zhihu"))
}

// TestFavoriteAccounts_LibraryViewGroupsBySite 凭证库页视图：固定包含 B站/知乎/X 分区；
// 其它站点按字母序追加；账号不含明文 cookie。
func TestFavoriteAccounts_LibraryViewGroupsBySite(t *testing.T) {
	ctx := context.Background()
	fav, _, creds := newFavoriteAccountService(t)

	_, err := fav.SaveSiteCookie(ctx, "bilibili", "主号", "SESSDATA=one")
	require.NoError(t, err)
	_, err = fav.SaveSiteCookie(ctx, "custom-site", "自定义", "token=abc")
	require.NoError(t, err)
	// 非 cookie 字段不创建账号，也不应产生额外分区。
	require.NoError(t, creds.SetField(ctx, "weibo", "extra", "x"))

	lib, err := fav.ListCredentialLibrary(ctx)
	require.NoError(t, err)
	require.Len(t, lib.Sites, 4)
	require.Equal(t, "bilibili", lib.Sites[0].Site)
	require.Len(t, lib.Sites[0].Accounts, 1)
	require.Equal(t, "主号", lib.Sites[0].Accounts[0].Label)
	require.Equal(t, "bilibili", lib.Sites[0].Accounts[0].Site)
	require.Equal(t, "zhihu", lib.Sites[1].Site)
	require.Empty(t, lib.Sites[1].Accounts)
	require.Equal(t, "x", lib.Sites[2].Site)
	require.Equal(t, "custom-site", lib.Sites[3].Site)
	require.Len(t, lib.Sites[3].Accounts, 1)
}

// TestFavoriteAccounts_LogoutClearsModelAndUnified 退出全部登录：清空收藏模型账号与统一凭证 cookie。
func TestFavoriteAccounts_LogoutClearsModelAndUnified(t *testing.T) {
	ctx := context.Background()
	fav, _, creds := newFavoriteAccountService(t)

	_, err := fav.SaveSiteCookie(ctx, "bilibili", "主号", "SESSDATA=one")
	require.NoError(t, err)
	require.NotEmpty(t, creds.GetCookie(ctx, "bilibili"))

	require.NoError(t, fav.LogoutSiteCookieAccounts(ctx, "bilibili"))
	view, err := fav.GetCredentialView(ctx, "bilibili")
	require.NoError(t, err)
	require.Empty(t, view.Accounts)
	require.Empty(t, creds.GetCookie(ctx, "bilibili"))
}

// TestFavoriteAccounts_ViewExposesFields 视图返回统一字段表的全部字段；顶层 Cookie 是 cookie 字段的兼容别名。
func TestFavoriteAccounts_ViewExposesFields(t *testing.T) {
	ctx := context.Background()
	fav, _, creds := newFavoriteAccountService(t)

	require.NoError(t, creds.SetFields(ctx, "bilibili", map[string]string{
		"cookie": "SESSDATA=one",
		"token":  "bili-token-1",
		"extra":  "bili-extra-1",
	}))

	view, err := fav.GetCredentialView(ctx, "bilibili")
	require.NoError(t, err)
	require.Equal(t, "SESSDATA=one", view.Cookie)
	require.Equal(t, map[string]string{
		"cookie": "SESSDATA=one",
		"token":  "bili-token-1",
		"extra":  "bili-extra-1",
	}, view.Fields)
	require.True(t, view.Configured)
}

// TestFavoriteAccounts_SaveCookieKeepsOtherFields 保存 cookie 只写 cookie 字段，
// 同站点其它字段（token/extra）保留不被覆盖。
func TestFavoriteAccounts_SaveCookieKeepsOtherFields(t *testing.T) {
	ctx := context.Background()
	fav, _, creds := newFavoriteAccountService(t)

	require.NoError(t, creds.SetFields(ctx, "zhihu", map[string]string{
		"token": "zhihu-token-1",
		"extra": "zhihu-extra-1",
	}))

	_, err := fav.SaveSiteCookie(ctx, "zhihu", "知乎号", "z_c0=zhihu")
	require.NoError(t, err)

	view, err := fav.GetCredentialView(ctx, "zhihu")
	require.NoError(t, err)
	require.Equal(t, "z_c0=zhihu", view.Cookie)
	require.Equal(t, "z_c0=zhihu", view.Fields["cookie"])
	require.Equal(t, "zhihu-token-1", view.Fields["token"])
	require.Equal(t, "zhihu-extra-1", view.Fields["extra"])
}

// TestFavoriteAccounts_UnknownSiteEmptyFields 未配置站点返回空字段表，不 panic、不回写空结构。
func TestFavoriteAccounts_UnknownSiteEmptyFields(t *testing.T) {
	ctx := context.Background()
	fav, _, _ := newFavoriteAccountService(t)

	view, err := fav.GetCredentialView(ctx, "x")
	require.NoError(t, err)
	require.Empty(t, view.Cookie)
	require.Empty(t, view.Fields)
	require.False(t, view.Configured)
	require.Empty(t, view.Accounts)
}

// TestFavoriteAccounts_SaveTokenFields 非 cookie 凭证（token/apiKey）走通用字段表保存：
// 保存后 configured=true、账号存在、无 cookie 字段也不产生空 cookie 异常；账号可删除/退出。
func TestFavoriteAccounts_SaveTokenFields(t *testing.T) {
	ctx := context.Background()
	fav, _, _ := newFavoriteAccountService(t)

	account, err := fav.SaveCredentialFields(ctx, "githubstars", "GitHub 账号", "plugin:githubstars", map[string]string{
		"token": "ghp_secret",
	})
	require.NoError(t, err)
	require.True(t, account.Primary)
	require.Empty(t, account.Cookie)
	require.Equal(t, "ghp_secret", account.Fields["token"])

	view, err := fav.GetCredentialView(ctx, "githubstars")
	require.NoError(t, err)
	require.True(t, view.Configured)
	require.Empty(t, view.Cookie)
	require.Len(t, view.Accounts, 1)
	require.Equal(t, account.ID, view.Accounts[0].ID)
	require.Empty(t, view.Accounts[0].Cookie)
	require.Equal(t, "ghp_secret", view.Accounts[0].Fields["token"])

	// 删除该账号后视图清空、configured=false。
	require.NoError(t, fav.DeleteSiteCookieAccount(ctx, "githubstars", account.ID))
	view, err = fav.GetCredentialView(ctx, "githubstars")
	require.NoError(t, err)
	require.False(t, view.Configured)
	require.Empty(t, view.Accounts)
}

// TestFavoriteAccounts_SaveBlankFieldsLogsOut 字段表全部为空白时等价退出该站点账号（清空账号与共享字段）。
func TestFavoriteAccounts_SaveBlankFieldsLogsOut(t *testing.T) {
	ctx := context.Background()
	fav, _, _ := newFavoriteAccountService(t)

	_, err := fav.SaveCredentialFields(ctx, "githubstars", "", "", map[string]string{"token": "   "})
	require.NoError(t, err)

	view, err := fav.GetCredentialView(ctx, "githubstars")
	require.NoError(t, err)
	require.False(t, view.Configured)
	require.Empty(t, view.Accounts)
}

// TestFavoriteAccounts_LogoutClearsTokenFields 非 cookie 凭证退出（或空字段保存）后，
// 账号与规范字段表里的 token 一并清空，避免插件兜底读到残留 Token。
func TestFavoriteAccounts_LogoutClearsTokenFields(t *testing.T) {
	ctx := context.Background()
	fav, _, creds := newFavoriteAccountService(t)

	_, err := fav.SaveCredentialFields(ctx, "github.com", "GitHub PAT", "plugin:githubstars", map[string]string{
		"token": "ghp_secret",
	})
	require.NoError(t, err)
	require.Equal(t, "ghp_secret", creds.GetField(ctx, "github.com", "token"))

	require.NoError(t, fav.LogoutSiteCookieAccounts(ctx, "github.com"))
	view, err := fav.GetCredentialView(ctx, "github.com")
	require.NoError(t, err)
	require.False(t, view.Configured)
	require.Empty(t, view.Accounts)
	require.Empty(t, creds.GetField(ctx, "github.com", "token"))
	require.Empty(t, view.Fields["token"])
}

// TestFavoriteAccounts_ProfileEnrichment 昵称/头像补全结果落在收藏模型记录上。
func TestFavoriteAccounts_ProfileEnrichment(t *testing.T) {
	ctx := context.Background()
	db := testutil.NewTestDB(t)
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	creds := service.NewSiteCredentialService(settingsRepo)
	resolver := &stubProfileResolver{profiles: map[string]service.SiteProfile{
		"bilibili:SESSDATA=one": {Name: "测试UP", Avatar: "https://i0.hdslb.com/face.jpg"},
	}}
	fav := service.NewFavoriteService(favRepo, settingsRepo, creds, nil).
		WithSiteProfileResolver(resolver)

	account, err := fav.SaveSiteCookie(ctx, "bilibili", "", "SESSDATA=one")
	require.NoError(t, err)
	require.Equal(t, "测试UP", account.Name)
	require.Equal(t, "https://i0.hdslb.com/face.jpg", account.Avatar)

	view, err := fav.GetCredentialView(ctx, "bilibili")
	require.NoError(t, err)
	require.Equal(t, "测试UP", view.Accounts[0].Name)
}
