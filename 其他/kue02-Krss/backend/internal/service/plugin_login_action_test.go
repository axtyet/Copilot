package service_test

import (
	"context"
	"encoding/json"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

// 登录动作发现（service.LoginActions，backend/internal/service/plugin_login_action.go）黑盒用例。
//
// 被测口径：
//   - 只收 `result=qr` 且声明了 `loginSite` 的 schema 动作；
//   - 停用插件、动作级权限未满足、未声明 loginSite 的动作不下发；
//   - 宿主零站点硬编码：站点名原样来自插件声明，测试里也不做站点枚举分支。

type loginActionPlugin struct {
	meta plugin.Meta
}

func (p *loginActionPlugin) Meta() plugin.Meta                          { return p.meta }
func (p *loginActionPlugin) Actions() []plugin.Action                   { return nil }
func (p *loginActionPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p *loginActionPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p *loginActionPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }

type loginActionsFixture struct {
	reg    *plugin.Registry
	svc    service.PluginService
	grants service.PluginGrantsService
}

func newLoginActionsFixture(t *testing.T, withGrants bool, plugins ...*loginActionPlugin) *loginActionsFixture {
	t.Helper()
	reg := plugin.NewRegistry()
	for _, p := range plugins {
		require.NoError(t, reg.Register(p))
	}
	var opts []service.PluginServiceOption
	if withGrants {
		opts = append(opts, service.WithPluginGrantRepo(repository.NewPluginGrantRepository(testutil.NewTestDB(t))))
	}
	svc := service.NewPluginService(reg, newFakePluginRepo(), newSettingsStub(), opts...)
	grants, ok := svc.(service.PluginGrantsService)
	require.True(t, ok, "service 必须实现 PluginGrantsService")
	return &loginActionsFixture{reg: reg, svc: svc, grants: grants}
}

func (f *loginActionsFixture) loginActions(ctx context.Context) []service.LoginAction {
	return f.grants.LoginActions(ctx)
}

func schemaWithActions(actions ...plugin.SchemaAction) *plugin.SettingsSchema {
	return &plugin.SettingsSchema{Groups: []plugin.SchemaGroup{
		{ID: "login", Actions: actions},
	}}
}

// TestLoginActions_KeepsOnlyQrLoginActions 非 qr 结果、qr 但没声明 loginSite 的动作都被剔除。
func TestLoginActions_KeepsOnlyQrLoginActions(t *testing.T) {
	ctx := context.Background()
	p := &loginActionPlugin{meta: plugin.Meta{
		ID: "demo", Name: "Demo", Builtin: true,
		Settings: schemaWithActions(
			plugin.SchemaAction{ID: "start", Label: "扫码登录", Result: "qr", PollAction: "poll", LoginSite: "bilibili"},
			plugin.SchemaAction{ID: "clean", Label: "清除凭证", Result: "toast", LoginSite: "zhihu"},
			plugin.SchemaAction{ID: "anon", Label: "匿名码", Result: "qr", LoginSite: ""},
			plugin.SchemaAction{ID: "blank", Label: "空白站点", Result: "qr", LoginSite: "   "},
		),
	}}
	f := newLoginActionsFixture(t, true, p)

	res := f.loginActions(ctx)
	require.Len(t, res, 1)
	item := res[0]
	require.Equal(t, "demo", item.PluginID)
	require.Equal(t, "Demo", item.PluginName)
	require.Equal(t, "start", item.Action)
	require.Equal(t, "扫码登录", item.Label)
	require.Equal(t, "bilibili", item.Site)
	require.Equal(t, "poll", item.PollAction)
}

// TestLoginActions_ExternalGrantGate 外部插件动作级权限未授权不下发，授权后出现。
func TestLoginActions_ExternalGrantGate(t *testing.T) {
	ctx := context.Background()
	p := &loginActionPlugin{meta: plugin.Meta{
		ID: "ext-login", Name: "外部登录",
		Permissions: []string{plugin.PermissionEntriesRead},
		Settings: schemaWithActions(
			plugin.SchemaAction{ID: "start", Result: "qr", LoginSite: "bilibili", Permissions: []string{plugin.PermissionEntriesRead}},
		),
	}}
	f := newLoginActionsFixture(t, true, p)

	require.Empty(t, f.loginActions(ctx), "动作所需能力未授权 ⇒ 不下发")

	_, err := f.grants.SetPluginGrants(ctx, "ext-login", []string{plugin.PermissionEntriesRead}, nil, nil, "user")
	require.NoError(t, err)
	require.Len(t, f.loginActions(ctx), 1)
}

// TestLoginActions_DisabledPluginDropped 停用插件的登录动作不出现。
func TestLoginActions_DisabledPluginDropped(t *testing.T) {
	ctx := context.Background()
	p := &loginActionPlugin{meta: plugin.Meta{
		ID: "off-login", Name: "已停用", Builtin: true,
		Settings: schemaWithActions(
			plugin.SchemaAction{ID: "start", Result: "qr", LoginSite: "bilibili"},
		),
	}}
	f := newLoginActionsFixture(t, true, p)

	_, err := f.svc.SetEnabled(ctx, "off-login", false)
	require.NoError(t, err)
	require.Empty(t, f.loginActions(ctx))
}

// TestLoginActions_WithoutGrantRepoPasses 没接授权仓储时退回「声明即放行」的旧口径。
func TestLoginActions_WithoutGrantRepoPasses(t *testing.T) {
	ctx := context.Background()
	p := &loginActionPlugin{meta: plugin.Meta{
		ID: "ext-plain", Name: "外部无门槛",
		Permissions: []string{plugin.PermissionEntriesRead},
		Settings: schemaWithActions(
			plugin.SchemaAction{ID: "start", Result: "qr", LoginSite: "zhihu", Permissions: []string{plugin.PermissionEntriesRead}},
		),
	}}
	f := newLoginActionsFixture(t, false, p)

	require.Len(t, f.loginActions(ctx), 1)
}

// TestLoginActions_EmptyResult 一条都不合格时是空切片（下发 JSON 为 []，不是 null）。
func TestLoginActions_EmptyResult(t *testing.T) {
	ctx := context.Background()
	p := &loginActionPlugin{meta: plugin.Meta{ID: "bare", Name: "空白插件"}}
	f := newLoginActionsFixture(t, true, p)

	res := f.loginActions(ctx)
	require.NotNil(t, res)
	require.Empty(t, res)
	raw, err := json.Marshal(res)
	require.NoError(t, err)
	require.Contains(t, string(raw), `[]`)
}

// TestLoginActions_SitePassedThrough 站点名原样透传：宿主不裁剪、不映射、不枚举站点。
func TestLoginActions_SitePassedThrough(t *testing.T) {
	ctx := context.Background()
	p := &loginActionPlugin{meta: plugin.Meta{
		ID: "multi", Name: "多站", Builtin: true,
		Settings: schemaWithActions(
			plugin.SchemaAction{ID: "start-a", Result: "qr", LoginSite: "site-a"},
			plugin.SchemaAction{ID: "start-b", Result: "qr", LoginSite: "site-b"},
		),
	}}
	f := newLoginActionsFixture(t, true, p)

	res := f.loginActions(ctx)
	require.Len(t, res, 2)
	require.Equal(t, []string{"site-a", "site-b"}, []string{res[0].Site, res[1].Site})
}

// TestLoginActions_RevokedAfterGrantDropped 授权撤销后，登录动作从发现清单消失。
func TestLoginActions_RevokedAfterGrantDropped(t *testing.T) {
	ctx := context.Background()
	p := &loginActionPlugin{meta: plugin.Meta{
		ID: "revoke-login", Name: "撤销登录",
		Permissions: []string{plugin.PermissionEntriesRead},
		Settings: schemaWithActions(
			plugin.SchemaAction{ID: "start", Result: "qr", LoginSite: "zhihu", Permissions: []string{plugin.PermissionEntriesRead}},
		),
	}}
	f := newLoginActionsFixture(t, true, p)

	_, err := f.grants.SetPluginGrants(ctx, "revoke-login", []string{plugin.PermissionEntriesRead}, nil, nil, "user")
	require.NoError(t, err)
	require.Len(t, f.loginActions(ctx), 1)

	// 清空能力授权 ⇒ 视为撤销，动作不再下发。
	_, err = f.grants.SetPluginGrants(ctx, "revoke-login", nil, nil, nil, "user")
	require.NoError(t, err)
	require.Empty(t, f.loginActions(ctx))
}

// TestLoginActions_TwoRealSites 启用且已授权时，B站/知乎两个评论插件的登录动作都按站点下发；
// 未注册（卸载/不存在）的插件自然不进入清单，也不报错。
func TestLoginActions_TwoRealSites(t *testing.T) {
	ctx := context.Background()
	bili := &loginActionPlugin{meta: plugin.Meta{
		ID: "bilicomments", Name: "B站评论", Builtin: true,
		Settings: schemaWithActions(
			plugin.SchemaAction{ID: "login.start", Result: "qr", PollAction: "login.poll", LoginSite: "bilibili"},
		),
	}}
	zhihu := &loginActionPlugin{meta: plugin.Meta{
		ID: "zhihucomments", Name: "知乎评论", Builtin: true,
		Settings: schemaWithActions(
			plugin.SchemaAction{ID: "login.start", Result: "qr", PollAction: "login.poll", LoginSite: "zhihu"},
		),
	}}
	f := newLoginActionsFixture(t, true, bili, zhihu)

	res := f.loginActions(ctx)
	require.Len(t, res, 2)
	require.Equal(t, []string{"bilibili", "zhihu"}, []string{res[0].Site, res[1].Site})
	require.Equal(t, []string{"bilicomments", "zhihucomments"}, []string{res[0].PluginID, res[1].PluginID})
	require.Equal(t, "login.poll", res[0].PollAction)
}
