package service_test

import (
	"context"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

type pluginCredentialFixture struct {
	svc           service.PluginService
	creds         service.SiteCredentialService
	grantsService service.PluginGrantsService
}

func newPluginCredentialFixture(t *testing.T, meta plugin.Meta) *pluginCredentialFixture {
	t.Helper()
	stub := newSettingsStub()
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(fakePluginWithAction{meta: meta, action: fakeAction{id: "noop"}}))
	creds := service.NewSiteCredentialService(stub)
	svc := service.NewPluginService(reg, newFakePluginRepo(), stub,
		service.WithSiteCredentials(creds),
		service.WithPluginGrantRepo(repository.NewPluginGrantRepository(testutil.NewTestDB(t))),
	)
	grantsService, ok := svc.(service.PluginGrantsService)
	require.True(t, ok)
	return &pluginCredentialFixture{svc: svc, creds: creds, grantsService: grantsService}
}

// TestPluginCredentials_RequiresDeclaredAndGrantedPermission 外部插件必须申请 credentials 能力并获授权；
// 未申请 / 未授权一律 403 类错误；内置插件不受影响。
func TestPluginCredentials_RequiresDeclaredAndGrantedPermission(t *testing.T) {
	ctx := context.Background()

	// 没申请 credentials：读写都拒绝。
	undeclared := newPluginCredentialFixture(t, plugin.Meta{
		ID: "no-perm", Name: "no-perm", Permissions: []string{plugin.PermissionSettings},
		CredentialSites: []string{"bilibili"},
	})
	_, err := undeclared.svc.(interface {
		PluginCredentials(context.Context, string) (map[string]map[string]string, error)
	}).PluginCredentials(ctx, "no-perm")
	require.ErrorIs(t, err, service.ErrPluginCredentialPermissionUndeclared)
	_, err = undeclared.svc.(interface {
		PutPluginCredentials(context.Context, string, string, map[string]string) (map[string]map[string]string, error)
	}).PutPluginCredentials(ctx, "no-perm", "bilibili", map[string]string{"cookie": "SESSDATA=x"})
	require.ErrorIs(t, err, service.ErrPluginCredentialPermissionUndeclared)

	// 申请了但未授权：拒绝。
	declared := newPluginCredentialFixture(t, plugin.Meta{
		ID: "declared", Name: "declared", Permissions: []string{plugin.PermissionSettings, plugin.PermissionCredentials},
		CredentialSites: []string{"bilibili"},
	})
	provider := declared.svc.(interface {
		PluginCredentials(context.Context, string) (map[string]map[string]string, error)
	})
	_, err = provider.PluginCredentials(ctx, "declared")
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)
	_, err = declared.grantsService.SetPluginGrants(ctx, "declared", []string{plugin.PermissionCredentials}, nil, nil, "user")
	require.NoError(t, err)
	_, err = provider.PluginCredentials(ctx, "declared")
	require.NoError(t, err)
}

// TestPluginCredentials_AccountSelectionAndFallback 插件按站点选择凭证库账号：
// 默认用共享 cookie；选了账号后返回所选账号 cookie；所选账号被删退回默认；写入新 cookie 自动选新账号。
func TestPluginCredentials_AccountSelectionAndFallback(t *testing.T) {
	ctx := context.Background()
	f := newPluginCredentialFixture(t, plugin.Meta{
		ID: "comments", Name: "comments", Builtin: true,
		CredentialSites: []string{"bilibili"},
	})
	first, err := f.creds.SaveAccount(ctx, "bilibili", "主号", "SESSDATA=one", "")
	require.NoError(t, err)
	second, err := f.creds.SaveAccount(ctx, "bilibili", "小号", "SESSDATA=two", "plugin:comments")
	require.NoError(t, err)

	provider := f.svc.(interface {
		PluginCredentials(context.Context, string) (map[string]map[string]string, error)
		PutPluginCredentials(context.Context, string, string, map[string]string) (map[string]map[string]string, error)
		PluginCredentialAccounts(context.Context, string) (map[string][]service.CredentialLibraryAccount, map[string]string, error)
		SetPluginCredentialAccount(context.Context, string, string, string) (map[string]map[string]string, error)
	})

	// 默认用共享 cookie（最后保存的 second 是站点默认账号）。
	got, err := provider.PluginCredentials(ctx, "comments")
	require.NoError(t, err)
	require.Equal(t, "SESSDATA=two", got["bilibili"]["cookie"])

	// 插件挑 first 账号：只改该插件的选择，不改站点默认账号与共享 cookie。
	got, err = provider.SetPluginCredentialAccount(ctx, "comments", "bilibili", first.ID)
	require.NoError(t, err)
	require.Equal(t, "SESSDATA=one", got["bilibili"]["cookie"])
	require.Equal(t, "SESSDATA=two", f.creds.GetCookie(ctx, "bilibili"))

	accounts, selection, err := provider.PluginCredentialAccounts(ctx, "comments")
	require.NoError(t, err)
	require.Len(t, accounts["bilibili"], 2)
	require.Equal(t, first.ID, selection["bilibili"])
	require.Equal(t, second.ID, accounts["bilibili"][0].ID, "默认账号排在前面")

	// 所选账号被删：自动退回站点默认账号。
	require.NoError(t, f.creds.DeleteAccount(ctx, "bilibili", first.ID))
	got, err = provider.PluginCredentials(ctx, "comments")
	require.NoError(t, err)
	require.Equal(t, "SESSDATA=two", got["bilibili"]["cookie"])

	// 通过 PUT /credentials 写入新 cookie：自动把该插件的选择切到新账号。
	got, err = provider.PutPluginCredentials(ctx, "comments", "bilibili", map[string]string{"cookie": "SESSDATA=three"})
	require.NoError(t, err)
	require.Equal(t, "SESSDATA=three", got["bilibili"]["cookie"])
	_, selection, err = provider.PluginCredentialAccounts(ctx, "comments")
	require.NoError(t, err)
	require.NotEmpty(t, selection["bilibili"])
	require.NotEqual(t, second.ID, selection["bilibili"])

	// 清空 cookie：只让本插件退出登录，不删除站点凭证库账号/默认账号。
	before := f.creds.ListAccounts(ctx, "bilibili")
	got, err = provider.PutPluginCredentials(ctx, "comments", "bilibili", map[string]string{"cookie": ""})
	require.NoError(t, err)
	require.Empty(t, got["bilibili"]["cookie"])
	_, selection, err = provider.PluginCredentialAccounts(ctx, "comments")
	require.NoError(t, err)
	require.Equal(t, "__none__", selection["bilibili"])
	require.Equal(t, len(before), len(f.creds.ListAccounts(ctx, "bilibili")), "清空插件 Cookie 不能删除凭证库账号")
	require.NotEmpty(t, f.creds.GetCookie(ctx, "bilibili"))

	// 哨兵状态下写入其它非 Cookie 字段：按未选择处理，更新站点默认账号而不是新建重复账号。
	got, err = provider.PutPluginCredentials(ctx, "comments", "bilibili", map[string]string{"apiKey": "key-1"})
	require.NoError(t, err)
	require.Equal(t, "key-1", got["bilibili"]["apiKey"])
	require.Equal(t, "SESSDATA=three", got["bilibili"]["cookie"], "写入字段后重新跟站点默认账号建立选择")
	require.Equal(t, len(before), len(f.creds.ListAccounts(ctx, "bilibili")), "非 Cookie 字段不应新建重复账号")
	_, selection, err = provider.PluginCredentialAccounts(ctx, "comments")
	require.NoError(t, err)
	require.NotEqual(t, second.ID, selection["bilibili"], "重新关联的是当前默认账号（three）")
}
