package service_test

import (
	"context"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"
)

func secretSettingsSchema(key string) *plugin.SettingsSchema {
	return &plugin.SettingsSchema{Groups: []plugin.SchemaGroup{{
		ID: "general", Title: "General",
		Fields: []plugin.SchemaField{{Key: key, Type: "password", Secret: true}},
	}}}
}

// TestUnifiedCredentials_DerivedSiteAndAutoPool 固定域名插件从 network.hosts 推导站点，
// 保存 secret 设置后自动入池，并把插件选择绑定到新账号；凭证库只暴露掩码字段。
func TestUnifiedCredentials_DerivedSiteAndAutoPool(t *testing.T) {
	ctx := context.Background()
	f := newPluginCredentialFixture(t, plugin.Meta{
		ID: "deepl", Name: "DeepL", Builtin: true,
		Permissions: []string{plugin.PermissionCredentials},
		Network:     &plugin.NetworkConfig{Hosts: []string{"api-free.deepl.com", "api.deepl.com"}},
		Settings:    secretSettingsSchema("api_key"),
	})
	creds := f.creds

	_, err := f.svc.PutSettings(ctx, "deepl", map[string]string{"api_key": "sk-deepl-1"})
	require.NoError(t, err)

	fields := creds.GetFields(ctx, "deepl.com")
	require.Equal(t, "sk-deepl-1", fields["api_key"])

	provider := f.svc.(interface {
		PluginCredentials(context.Context, string) (map[string]map[string]string, error)
	})
	got, err := provider.PluginCredentials(ctx, "deepl")
	require.NoError(t, err)
	require.Equal(t, "sk-deepl-1", got["deepl.com"]["api_key"])

	lib, err := creds.ListCredentialLibrary(ctx)
	require.NoError(t, err)
	var found bool
	for _, site := range lib.Sites {
		if site.Site != "deepl.com" {
			continue
		}
		found = true
		require.Len(t, site.Accounts, 1)
		require.Equal(t, service.PluginMaskedValue, site.Accounts[0].Fields["api_key"])
		require.NotContains(t, site.Accounts[0].Fields["api_key"], "sk-deepl")
	}
	require.True(t, found)
}

// TestUnifiedCredentials_AutoPoolRequiresDeclaredPermission 没有声明 credentials 权限的插件
// 保存敏感设置时不能自动进入共享凭证库。
func TestUnifiedCredentials_AutoPoolRequiresDeclaredPermission(t *testing.T) {
	ctx := context.Background()
	f := newPluginCredentialFixture(t, plugin.Meta{
		ID: "deepl", Name: "DeepL", Builtin: true,
		Network:  &plugin.NetworkConfig{Hosts: []string{"api.deepl.com"}},
		Settings: secretSettingsSchema("api_key"),
	})
	_, err := f.svc.PutSettings(ctx, "deepl", map[string]string{"api_key": "sk-no-perm"})
	require.NoError(t, err)
	require.Empty(t, f.creds.GetFields(ctx, "deepl.com")["api_key"])
}

// TestUnifiedCredentials_CatalogOnlyExposesSitesForCredentialPlugins Catalog 只给可访问凭证库的
// 插件返回站点：内置插件随宿主视为已获全部能力（与 requireCredentialAccess 同口径），外部插件
// 必须声明 credentials 权限；只有 network 出网、不读写凭证库的外部插件不能露出「站点凭证」区。
func TestUnifiedCredentials_CatalogOnlyExposesSitesForCredentialPlugins(t *testing.T) {
	ctx := context.Background()
	catalogSites := func(t *testing.T, f *pluginCredentialFixture, id string) []string {
		t.Helper()
		items, err := f.svc.Catalog(ctx)
		require.NoError(t, err)
		for i := range items {
			if items[i].ID == id {
				return items[i].CredentialSites
			}
		}
		t.Fatalf("plugin %q not found in catalog", id)
		return nil
	}
	serverURLSchema := &plugin.SettingsSchema{Groups: []plugin.SchemaGroup{{
		ID: "general", Title: "General",
		Fields: []plugin.SchemaField{{Key: "serverUrl", Type: "text", Default: "https://reader.example.org/"}},
	}}}

	// 外部插件仅用 network 出网：network.hosts / 显式 credentialSites / 自托管 URL 推导一律不露出。
	withoutCredentials := newPluginCredentialFixture(t, plugin.Meta{
		ID: "githubavatar", Name: "GitHub Avatar", Builtin: false,
		Permissions: []string{plugin.PermissionNetwork},
		Network:     &plugin.NetworkConfig{Hosts: []string{"github.com", "avatars.githubusercontent.com"}},
	})
	require.Empty(t, catalogSites(t, withoutCredentials, "githubavatar"))

	explicitWithoutCredentials := newPluginCredentialFixture(t, plugin.Meta{
		ID: "explicit-no-perm", Name: "Explicit NoPerm",
		Permissions:     []string{plugin.PermissionNetwork},
		CredentialSites: []string{"bilibili"},
	})
	require.Empty(t, catalogSites(t, explicitWithoutCredentials, "explicit-no-perm"))

	selfHostedWithoutCredentials := newPluginCredentialFixture(t, plugin.Meta{
		ID: "selfhosted-no-perm", Name: "SelfHosted NoPerm",
		Permissions:        []string{plugin.PermissionNetwork},
		Network:            &plugin.NetworkConfig{Hosts: []string{"*"}},
		CredentialSiteFrom: "serverUrl",
		Settings:           serverURLSchema,
	})
	require.Empty(t, catalogSites(t, selfHostedWithoutCredentials, "selfhosted-no-perm"))

	// 内置插件随宿主分发，不走外部权限声明，站点凭证区仍应展示。
	builtinWithoutDeclared := newPluginCredentialFixture(t, plugin.Meta{
		ID: "builtin-no-declared", Name: "Builtin NoDeclared", Builtin: true,
		Permissions: []string{plugin.PermissionNetwork},
		Network:     &plugin.NetworkConfig{Hosts: []string{"api.bilibili.com"}},
	})
	require.Equal(t, []string{"bilibili"}, catalogSites(t, builtinWithoutDeclared, "builtin-no-declared"))

	// 外部插件声明 credentials：network.hosts 与自托管 URL 推导照常返回。
	withCredentials := newPluginCredentialFixture(t, plugin.Meta{
		ID: "bilicomments", Name: "Bili Comments",
		Permissions: []string{plugin.PermissionNetwork, plugin.PermissionCredentials},
		Network:     &plugin.NetworkConfig{Hosts: []string{"api.bilibili.com"}},
	})
	require.Equal(t, []string{"bilibili"}, catalogSites(t, withCredentials, "bilicomments"))

	selfHostedWithCredentials := newPluginCredentialFixture(t, plugin.Meta{
		ID: "selfhosted-cred", Name: "SelfHosted Cred",
		Permissions:        []string{plugin.PermissionNetwork, plugin.PermissionCredentials},
		Network:            &plugin.NetworkConfig{Hosts: []string{"*"}},
		CredentialSiteFrom: "serverUrl",
		Settings:           serverURLSchema,
	})
	require.Equal(t, []string{"reader.example.org"}, catalogSites(t, selfHostedWithCredentials, "selfhosted-cred"))
}

// TestUnifiedCredentials_SelfHostedURLAcrossSubdomains 自托管插件通过 credentialSiteFrom 设置项
// 推导站点（保留端口），不同实例之间不共享账号。
func TestUnifiedCredentials_SelfHostedURLAcrossSubdomains(t *testing.T) {
	ctx := context.Background()
	f := newPluginCredentialFixture(t, plugin.Meta{
		ID: "miniflux", Name: "Miniflux", Builtin: true,
		Permissions:        []string{plugin.PermissionCredentials},
		Network:            &plugin.NetworkConfig{Hosts: []string{"*"}},
		CredentialSiteFrom: "serverUrl",
		Settings:           secretSettingsSchema("apiToken"),
	})
	_, err := f.svc.PutSettings(ctx, "miniflux", map[string]string{
		"serverUrl": "http://127.0.0.1:8080/", "apiToken": "mfx-token",
	})
	require.NoError(t, err)
	require.Equal(t, "mfx-token", f.creds.GetFields(ctx, "127.0.0.1:8080")["apiToken"])
	require.Empty(t, f.creds.GetFields(ctx, "127.0.0.1")["apiToken"])

	_, err = f.svc.PutSettings(ctx, "miniflux", map[string]string{
		"serverUrl": "https://reader.example.org/", "apiToken": "mfx-token-2",
	})
	require.NoError(t, err)
	require.Equal(t, "mfx-token-2", f.creds.GetFields(ctx, "reader.example.org")["apiToken"])
	require.Empty(t, f.creds.GetFields(ctx, "example.org")["apiToken"], "自托管实例不能被折叠成注册域")

	// 同注册域下的另一个实例必须独立存账号，不串读。
	readerAccount, err := f.creds.SaveAccountFields(ctx, "reader.example.org", "我的阅读器", "user", map[string]string{
		"apiToken": "mfx-reader-main", "extra": "reader-only",
	}, true)
	require.NoError(t, err)
	otherAccount, err := f.creds.SaveAccountFields(ctx, "other.example.org", "另一个实例", "user", map[string]string{
		"apiToken": "mfx-token-3", "extra": "other-only",
	}, true)
	require.NoError(t, err)
	require.NotEqual(t, readerAccount.ID, otherAccount.ID)
	readerFields := f.creds.GetFields(ctx, "reader.example.org")
	otherFields := f.creds.GetFields(ctx, "other.example.org")
	require.Equal(t, "reader-only", readerFields["extra"])
	require.Equal(t, "other-only", otherFields["extra"])
	require.NotContains(t, readerFields["extra"], "other")
	require.NotContains(t, otherFields["extra"], "reader")

	// 插件设置页返回的站点键与凭证库站点键一致；纯站点字符串也应能选中自托管实例账号。
	provider := f.svc.(interface {
		PluginCredentialAccounts(context.Context, string) (map[string][]service.CredentialLibraryAccount, map[string]string, error)
		SetPluginCredentialAccount(context.Context, string, string, string) (map[string]map[string]string, error)
	})
	selected, err := provider.SetPluginCredentialAccount(ctx, "miniflux", "reader.example.org", readerAccount.ID)
	require.NoError(t, err)
	require.Equal(t, "mfx-reader-main", selected["reader.example.org"]["apiToken"])
	accounts, _, err := provider.PluginCredentialAccounts(ctx, "miniflux")
	require.NoError(t, err)
	require.NotEmpty(t, accounts["reader.example.org"])
}

// TestUnifiedCredentials_MultiFieldAccountsAndPrimaryIsolation 同站点多账号任意字段；插件单独
// 选择账号后，站点默认账号切换不会反向覆盖该插件的设置。
func TestUnifiedCredentials_MultiFieldAccountsAndPrimaryIsolation(t *testing.T) {
	ctx := context.Background()
	f := newPluginCredentialFixture(t, plugin.Meta{
		ID: "deepl", Name: "DeepL", Builtin: true,
		Permissions: []string{plugin.PermissionCredentials},
		Network:     &plugin.NetworkConfig{Hosts: []string{"api.deepl.com"}},
		Settings:    secretSettingsSchema("api_key"),
	})
	creds := f.creds
	primary, err := creds.SaveAccountFields(ctx, "deepl.com", "主账号", "user", map[string]string{
		"api_key": "sk-primary", "team_token": "team-1",
	}, true)
	require.NoError(t, err)
	require.NotEmpty(t, primary.ID)

	_, err = f.svc.PutSettings(ctx, "deepl", map[string]string{"api_key": "sk-plugin"})
	require.NoError(t, err)

	// 凭证库里切默认账号（主账号改 key）：已单独选账号的插件保持原值。
	_, err = creds.UpdateAccountFields(ctx, "deepl.com", primary.ID, map[string]string{"api_key": "sk-primary-new", "team_token": ""})
	require.NoError(t, err)
	var updated *service.FavoriteCookieAccount
	for _, account := range creds.ListAccounts(ctx, "deepl.com") {
		if account.ID == primary.ID {
			a := account
			updated = &a
		}
	}
	require.NotNil(t, updated)
	require.Equal(t, "sk-primary-new", updated.Fields["api_key"])
	require.NotContains(t, updated.Fields, "team_token")

	sync := f.svc.(interface {
		SyncPluginSettingsFromSiteCredentials(context.Context, string)
	})
	sync.SyncPluginSettingsFromSiteCredentials(ctx, "https://api.deepl.com/")
	raw, ok := f.svc.PluginSetting(ctx, "deepl", "api_key")
	require.True(t, ok)
	require.Equal(t, "sk-plugin", raw, "插件单独选择的账号不应被默认账号覆盖")

	// 删掉插件所选账号后，回退站点默认账号并回写。
	_, err = f.svc.PutSettings(ctx, "deepl", map[string]string{"api_key": ""})
	require.NoError(t, err)
	lib, err := creds.ListCredentialLibrary(ctx)
	require.NoError(t, err)
	require.NotEmpty(t, lib.Sites)
}

// TestUnifiedCredentials_AccountsChangedWiring 模拟 main.go 的装配：通过凭证库修改/清除字段时，
// SiteCredentialService 的 accounts-changed 回调应端到端回写插件 secret 设置。
func TestUnifiedCredentials_AccountsChangedWiring(t *testing.T) {
	ctx := context.Background()
	stub := newSettingsStub()
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(fakePluginWithAction{
		meta: plugin.Meta{
			ID: "deepl", Name: "DeepL", Builtin: true,
			Permissions: []string{plugin.PermissionCredentials},
			Network:     &plugin.NetworkConfig{Hosts: []string{"api.deepl.com"}},
			Settings:    secretSettingsSchema("api_key"),
		},
		action: fakeAction{id: "noop"},
	}))
	var svc interface {
		service.PluginService
		SyncPluginSettingsFromSiteCredentials(context.Context, string)
	}
	creds := service.NewSiteCredentialService(stub,
		service.WithSiteCredentialAccountsChanged(func(ctx context.Context, site string) {
			if syncer, ok := svc.(interface {
				SyncPluginSettingsFromSiteCredentials(context.Context, string)
			}); ok {
				syncer.SyncPluginSettingsFromSiteCredentials(ctx, site)
			}
		}),
	)
	built := service.NewPluginService(reg, newFakePluginRepo(), stub, service.WithSiteCredentials(creds))
	var ok bool
	svc, ok = built.(interface {
		service.PluginService
		SyncPluginSettingsFromSiteCredentials(context.Context, string)
	})
	require.True(t, ok)

	// 模拟正常启动流程：先加载插件清单，注册表才拥有启用态。
	_, err := svc.Catalog(ctx)
	require.NoError(t, err)

	_, err = svc.PutSettings(ctx, "deepl", map[string]string{"api_key": "sk-before"})
	require.NoError(t, err)
	require.Equal(t, "sk-before", creds.GetFields(ctx, "deepl.com")["api_key"])
	accounts := creds.ListAccounts(ctx, "deepl.com")
	require.Len(t, accounts, 1)

	// 在凭证库页替换字段值：自动同步进插件设置（不靠重新保存插件设置）。
	_, err = creds.UpdateAccountFields(ctx, "deepl.com", accounts[0].ID, map[string]string{"api_key": "sk-after"})
	require.NoError(t, err)
	raw, ok := svc.PluginSetting(ctx, "deepl", "api_key")
	require.True(t, ok)
	require.Equal(t, "sk-after", raw)

	// 凭证库清空最后一个字段：账号被删除，插件 secret 设置同步清空。
	_, err = creds.UpdateAccountFields(ctx, "deepl.com", accounts[0].ID, map[string]string{"api_key": ""})
	require.NoError(t, err)
	raw, _ = svc.PluginSetting(ctx, "deepl", "api_key")
	require.Empty(t, raw)
	require.Empty(t, creds.GetFields(ctx, "deepl.com")["api_key"])
}

// TestUnifiedCredentials_ExplicitSitesOverrideAndMultiSiteBindings 多基础设施域名插件可以显式声明
// credentialSites（不让边缘域名污染凭证站点）；未显式声明且多站点时，secret 字段未指定 site 不猜测入池。
func TestUnifiedCredentials_ExplicitSitesOverrideAndMultiSiteBindings(t *testing.T) {
	ctx := context.Background()

	explicit := newPluginCredentialFixture(t, plugin.Meta{
		ID: "cloudflare-tunnel", Name: "Cloudflare Tunnel", Builtin: true,
		Permissions:     []string{plugin.PermissionCredentials},
		Network:         &plugin.NetworkConfig{Hosts: []string{"cloudflare.com", "trycloudflare.com", "argotunnel.com"}},
		CredentialSites: []string{"cloudflare.com"},
		Settings:        secretSettingsSchema("token"),
	})
	sites, err := explicit.svc.(interface {
		PluginCredentialSites(context.Context, string) ([]string, error)
	}).PluginCredentialSites(ctx, "cloudflare-tunnel")
	require.NoError(t, err)
	require.Equal(t, []string{"cloudflare.com"}, sites)
	_, err = explicit.svc.PutSettings(ctx, "cloudflare-tunnel", map[string]string{"token": "cf-token"})
	require.NoError(t, err)
	require.Equal(t, "cf-token", explicit.creds.GetFields(ctx, "cloudflare.com")["token"])
	require.Empty(t, explicit.creds.GetFields(ctx, "trycloudflare.com")["token"])

	// 无显式声明、network.hosts 有多个站点，且字段未指定 site：跳过自动入池，不猜测归属。
	multi := newPluginCredentialFixture(t, plugin.Meta{
		ID: "multi", Name: "Multi", Builtin: true,
		Permissions: []string{plugin.PermissionCredentials},
		Network:     &plugin.NetworkConfig{Hosts: []string{"cloudflare.com", "trycloudflare.com"}},
		Settings:    secretSettingsSchema("token"),
	})
	_, err = multi.svc.PutSettings(ctx, "multi", map[string]string{"token": "secret"})
	require.NoError(t, err)
	require.Empty(t, multi.creds.GetFields(ctx, "cloudflare.com")["token"])
	require.Empty(t, multi.creds.GetFields(ctx, "trycloudflare.com")["token"])

	// 字段显式 site 后按声明站点入池。
	siteSchema := secretSettingsSchema("token")
	siteSchema.Groups[0].Fields[0].Site = "cloudflare.com"
	withSite := newPluginCredentialFixture(t, plugin.Meta{
		ID: "multi-site", Name: "Multi Site", Builtin: true,
		Permissions: []string{plugin.PermissionCredentials},
		Network:     &plugin.NetworkConfig{Hosts: []string{"cloudflare.com", "trycloudflare.com"}},
		Settings:    siteSchema,
	})
	_, err = withSite.svc.PutSettings(ctx, "multi-site", map[string]string{"token": "secret-2"})
	require.NoError(t, err)
	require.Equal(t, "secret-2", withSite.creds.GetFields(ctx, "cloudflare.com")["token"])
}

// TestUnifiedCredentials_CredentialSiteFromSchemaDefault 仅在 schema 里声明默认 URL、未落盘设置时，
// credentialSiteFrom 仍能推导出默认实例站点。
func TestUnifiedCredentials_CredentialSiteFromSchemaDefault(t *testing.T) {
	ctx := context.Background()
	schema := &plugin.SettingsSchema{Groups: []plugin.SchemaGroup{{
		ID: "general", Title: "General",
		Fields: []plugin.SchemaField{
			{Key: "serverUrl", Type: "url", Default: "https://forum.example.org:8443/"},
			{Key: "apiToken", Type: "password", Secret: true},
		},
	}}}
	f := newPluginCredentialFixture(t, plugin.Meta{
		ID: "miniflux", Name: "Miniflux", Builtin: true,
		Permissions:        []string{plugin.PermissionCredentials},
		Network:            &plugin.NetworkConfig{Hosts: []string{"*"}},
		CredentialSiteFrom: "serverUrl",
		Settings:           schema,
	})
	sites, err := f.svc.(interface {
		PluginCredentialSites(context.Context, string) ([]string, error)
	}).PluginCredentialSites(ctx, "miniflux")
	require.NoError(t, err)
	require.Equal(t, []string{"forum.example.org:8443"}, sites)
}

// TestUnifiedCredentials_CatalogReconcileOnce Catalog 首次返回时补扫已有 secret；只补扫一次。
func TestUnifiedCredentials_CatalogReconcileOnce(t *testing.T) {
	ctx := context.Background()
	stub := newSettingsStub()
	stub.data["plugin.deepl.api_key"] = modelSetting("plugin.deepl.api_key", "sk-existing")
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(fakePluginWithAction{
		meta: plugin.Meta{
			ID: "deepl", Name: "DeepL", Builtin: true,
			Permissions: []string{plugin.PermissionCredentials},
			Network:     &plugin.NetworkConfig{Hosts: []string{"api.deepl.com"}},
			Settings:    secretSettingsSchema("api_key"),
		},
		action: fakeAction{id: "noop"},
	}))
	creds := service.NewSiteCredentialService(stub)
	svc := service.NewPluginService(reg, newFakePluginRepo(), stub, service.WithSiteCredentials(creds))
	_, err := svc.Catalog(ctx)
	require.NoError(t, err)
	require.Equal(t, "sk-existing", creds.GetFields(ctx, "deepl.com")["api_key"])

	// 首次补扫之后，仅写入插件设置（绕过 PutSettings）不会在后续 Catalog 被再次扫描。
	stub.data["plugin.deepl.api_key"] = modelSetting("plugin.deepl.api_key", "sk-late")
	_, err = svc.Catalog(ctx)
	require.NoError(t, err)
	require.Equal(t, "sk-existing", creds.GetFields(ctx, "deepl.com")["api_key"])
}

func modelSetting(key, value string) model.Setting {
	return model.Setting{Key: key, Value: value}
}

// TestUnifiedCredentials_ReconcilePluginSettingsCleared 在插件设置里清空唯一 secret 字段时，
// 只清该插件选择/来源账号里的对应字段，不残留旧值，也不影响其它账号。
func TestUnifiedCredentials_ReconcilePluginSettingsCleared(t *testing.T) {
	ctx := context.Background()
	f := newPluginCredentialFixture(t, plugin.Meta{
		ID: "deepl", Name: "DeepL", Builtin: true,
		Permissions: []string{plugin.PermissionCredentials},
		Network:     &plugin.NetworkConfig{Hosts: []string{"api.deepl.com"}},
		Settings:    secretSettingsSchema("api_key"),
	})
	other, err := f.creds.SaveAccountFields(ctx, "deepl.com", "其它账号", "user", map[string]string{"api_key": "sk-other"}, true)
	require.NoError(t, err)
	require.NotEmpty(t, other.ID)

	_, err = f.svc.PutSettings(ctx, "deepl", map[string]string{"api_key": "sk-plugin"})
	require.NoError(t, err)
	require.Equal(t, "sk-other", f.creds.GetFields(ctx, "deepl.com")["api_key"], "站点默认账号不变")

	_, err = f.svc.PutSettings(ctx, "deepl", map[string]string{"api_key": ""})
	require.NoError(t, err)
	require.Len(t, f.creds.ListAccounts(ctx, "deepl.com"), 1, "只清插件自己的账号/字段，不碰其它账号")
	require.Equal(t, "sk-other", f.creds.GetFields(ctx, "deepl.com")["api_key"])
	accounts, _, err := f.svc.(interface {
		PluginCredentialAccounts(context.Context, string) (map[string][]service.CredentialLibraryAccount, map[string]string, error)
	}).PluginCredentialAccounts(ctx, "deepl")
	require.NoError(t, err)
	require.Equal(t, service.PluginMaskedValue, accounts["deepl.com"][0].Fields["api_key"], "凭证库只展示掩码，但账号仍在")
}
