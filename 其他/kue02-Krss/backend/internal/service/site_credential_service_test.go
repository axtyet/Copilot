package service_test

import (
	"context"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"
)

// TestSiteCredential_GenericFieldReadWrite 统一凭证层：site → 字段 map 通用读写，无主账号语义。
func TestSiteCredential_GenericFieldReadWrite(t *testing.T) {
	ctx := context.Background()
	stub := newSettingsStub()
	svc := service.NewSiteCredentialService(stub)

	require.NoError(t, svc.SetField(ctx, "bilibili", "cookie", "SESSDATA=plain"))
	require.NoError(t, svc.SetField(ctx, "bilibili", "apiKey", "key-123"))

	fields := svc.GetFields(ctx, "bilibili")
	require.Equal(t, "SESSDATA=plain", fields["cookie"])
	require.Equal(t, "key-123", fields["apiKey"])
	require.Equal(t, "SESSDATA=plain", svc.GetCookie(ctx, "bilibili"))
	require.Equal(t, "key-123", svc.GetField(ctx, "bilibili", "apiKey"))

	// 空值删除该字段；整表空后删除规范键。
	require.NoError(t, svc.SetField(ctx, "bilibili", "apiKey", ""))
	fields = svc.GetFields(ctx, "bilibili")
	require.NotContains(t, fields, "apiKey")
	require.NoError(t, svc.SetField(ctx, "bilibili", "cookie", ""))
	require.Empty(t, svc.GetFields(ctx, "bilibili"))
}

// TestSiteCredential_ArbitrarySiteAccepted 统一层不按固定白名单拒绝站点；站点可见性由插件声明校验。
func TestSiteCredential_ArbitrarySiteAccepted(t *testing.T) {
	ctx := context.Background()
	stub := newSettingsStub()
	svc := service.NewSiteCredentialService(stub)

	require.NoError(t, svc.SetField(ctx, "custom-site", "token", "tok-1"))
	require.Equal(t, "tok-1", svc.GetField(ctx, "custom-site", "token"))
}

// TestSiteCredential_LegacyCookieFallback 旧单值键 / 旧多账号数组 / legacy 插件键作为回退来源读取。
func TestSiteCredential_LegacyCookieFallback(t *testing.T) {
	ctx := context.Background()

	// 旧单值键。
	single := newSettingsStub()
	require.NoError(t, single.Set(ctx, "site.zhihu.cookie", "z_c0=legacy-single"))
	require.Equal(t, "z_c0=legacy-single", service.NewSiteCredentialService(single).GetCookie(ctx, "zhihu"))

	// 旧多账号数组：取第一个非空 cookie。
	array := newSettingsStub()
	require.NoError(t, array.Set(ctx, "site.zhihu.cookies", `[{"cookie":"z_c0=array-first","primary":true},{"cookie":"z_c0=array-second"}]`))
	require.Equal(t, "z_c0=array-first", service.NewSiteCredentialService(array).GetCookie(ctx, "zhihu"))

	// legacy 插件设置键回退。
	legacy := newSettingsStub()
	require.NoError(t, legacy.Set(ctx, "plugin.zhihucomments.zhihu_cookie", "z_c0=legacy-plugin"))
	require.Equal(t, "z_c0=legacy-plugin", service.NewSiteCredentialService(legacy).GetCookie(ctx, "zhihu"))
}

// TestPluginCredentials_DeclaredSitesAndGenericFields 插件凭证 API：只回声明站点；任意字段通用读写；
// 多插件声明同一站点共享同一份字段。
func TestPluginCredentials_DeclaredSitesAndGenericFields(t *testing.T) {
	ctx := context.Background()
	stub := newSettingsStub()
	require.NoError(t, stub.Set(ctx, "site.bilibili.cookie", "SESSDATA=secret"))

	reg := plugin.NewRegistry()
	declared := fakePluginWithAction{meta: plugin.Meta{
		ID: "comments", Name: "comments", Builtin: true,
		CredentialSites: []string{"bilibili"},
	}, action: fakeAction{id: "noop"}}
	require.NoError(t, reg.Register(declared))
	shared := fakePluginWithAction{meta: plugin.Meta{
		ID: "comments-2", Name: "comments-2", Builtin: true,
		CredentialSites: []string{"bilibili"},
	}, action: fakeAction{id: "noop"}}
	require.NoError(t, reg.Register(shared))
	undeclared := fakePluginWithAction{meta: plugin.Meta{ID: "plain", Name: "plain", Builtin: true}, action: fakeAction{id: "noop"}}
	require.NoError(t, reg.Register(undeclared))

	svc := service.NewPluginService(reg, newFakePluginRepo(), stub,
		service.WithSiteCredentials(service.NewSiteCredentialService(stub)))
	provider, ok := svc.(interface {
		PluginCredentials(context.Context, string) (map[string]map[string]string, error)
		PutPluginCredentials(context.Context, string, string, map[string]string) (map[string]map[string]string, error)
	})
	require.True(t, ok)

	got, err := provider.PluginCredentials(ctx, "comments")
	require.NoError(t, err)
	require.Contains(t, got, "bilibili")
	require.NotContains(t, got, "zhihu")
	require.Equal(t, "SESSDATA=secret", got["bilibili"]["cookie"])

	// 多字段通用写入（token/apiKey 等任意字段名）。
	out, err := provider.PutPluginCredentials(ctx, "comments", "bilibili", map[string]string{
		"cookie": "SESSDATA=new", "apiKey": "key-9",
	})
	require.NoError(t, err)
	require.Equal(t, "SESSDATA=new", out["bilibili"]["cookie"])
	require.Equal(t, "key-9", out["bilibili"]["apiKey"])

	// 声明同一站点的另一个插件看到同一份共享值。
	other, err := provider.PluginCredentials(ctx, "comments-2")
	require.NoError(t, err)
	require.Equal(t, "SESSDATA=new", other["bilibili"]["cookie"])
	require.Equal(t, "key-9", other["bilibili"]["apiKey"])

	// 未声明站点：读空、写拒绝。
	empty, err := provider.PluginCredentials(ctx, "plain")
	require.NoError(t, err)
	require.Empty(t, empty)
	_, err = provider.PutPluginCredentials(ctx, "comments", "zhihu", map[string]string{"cookie": "x"})
	require.ErrorIs(t, err, service.ErrPluginCredentialSiteUndeclared)
	_, err = provider.PutPluginCredentials(ctx, "plain", "bilibili", map[string]string{"cookie": "x"})
	require.ErrorIs(t, err, service.ErrPluginCredentialSiteUndeclared)
}
