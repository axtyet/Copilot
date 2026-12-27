package service_test

import (
	"context"
	"errors"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

type stubPluginHost struct {
	values map[string]string
	err    error
	calls  []string
}

func (h *stubPluginHost) GetSettings(_ context.Context, id string) (map[string]string, error) {
	h.calls = append(h.calls, id)
	if h.err != nil {
		return nil, h.err
	}
	return h.values, nil
}

type stubPluginWriter struct {
	calls []map[string]string
	ids   []string
	err   error
}

func (w *stubPluginWriter) PutSettings(_ context.Context, id string, values map[string]string) (service.PluginSettingsResult, error) {
	w.ids = append(w.ids, id)
	clone := make(map[string]string, len(values))
	for k, v := range values {
		clone[k] = v
	}
	w.calls = append(w.calls, clone)
	if w.err != nil {
		return service.PluginSettingsResult{}, w.err
	}
	return service.PluginSettingsResult{Values: values}, nil
}

// TestSiteCredential_HostReadAndCaches 外部插件进程里的 Cookie 作为回退来源；读到后缓存进规范键。
func TestSiteCredential_HostReadAndCaches(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	settingsRepo := repository.NewSettingsRepository(db)
	require.NoError(t, settingsRepo.Set(ctx, "site.zhihu.cookie", "z_c0=stale"))

	host := &stubPluginHost{values: map[string]string{"zhihu_cookie": " z_c0=from-plugin "}}
	cred := service.NewSiteCredentialService(settingsRepo,
		service.WithSiteCredentialPluginHost(host),
	)

	cookie := cred.GetCookie(ctx, "zhihu")
	require.Equal(t, "z_c0=from-plugin", cookie)
	require.Equal(t, []string{"zhihucomments"}, host.calls)

	// 回退来源读到的 cookie 缓存进规范键；插件停机时仍能兜底。
	cached, err := settingsRepo.Get(ctx, "site.zhihu.credentials")
	require.NoError(t, err)
	require.NotNil(t, cached)
	require.Contains(t, cached.Value, "z_c0=from-plugin")

	// 插件显式清空（插件自己退出登录）→ 只清插件自己，系统级凭证保持不动。
	host.values = map[string]string{"zhihu_cookie": ""}
	require.Equal(t, "z_c0=from-plugin", cred.GetCookie(ctx, "zhihu"))

	// 插件宿主不可用 → 系统级凭证仍可用。
	host.err = errors.New("plugin not running")
	require.Equal(t, "z_c0=from-plugin", cred.GetCookie(ctx, "zhihu"))
}

// TestSiteCredential_WriteMirrorsPlugin cookie 字段保存时最佳努力镜像给旧评论插件进程。
func TestSiteCredential_WriteMirrorsPlugin(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	settingsRepo := repository.NewSettingsRepository(db)
	writer := &stubPluginWriter{}
	cred := service.NewSiteCredentialService(settingsRepo,
		service.WithSiteCredentialPluginWriter(writer),
	)

	require.NoError(t, cred.SetField(ctx, "bilibili", "cookie", " SESSDATA=abc; bili_jct=xyz "))
	require.Len(t, writer.calls, 1)
	require.Equal(t, []string{"bilicomments"}, writer.ids)
	require.Equal(t, "SESSDATA=abc; bili_jct=xyz", writer.calls[0]["bili_cookie"])

	stored, err := settingsRepo.Get(ctx, "site.bilibili.credentials")
	require.NoError(t, err)
	require.NotNil(t, stored)
	require.Contains(t, stored.Value, "SESSDATA=abc; bili_jct=xyz")

	// 插件写入失败不阻塞统一凭证保存。
	writer.err = errors.New("plugin down")
	require.NoError(t, cred.SetField(ctx, "zhihu", "cookie", "z_c0=still-saved"))
	require.Equal(t, "z_c0=still-saved", cred.GetCookie(ctx, "zhihu"))
}

// TestSiteCredential_LegacyPluginKeyFallback 旧插件设置键是只读回退来源；统一层已有值时优先统一层。
func TestSiteCredential_LegacyPluginKeyFallback(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	settingsRepo := repository.NewSettingsRepository(db)

	// 系统级没有凭证时，可回退到 legacy 插件键（兼容老数据）。
	require.NoError(t, settingsRepo.Set(ctx, "plugin.zhihucomments.zhihu_cookie", "z_c0=legacy"))
	host := &stubPluginHost{values: map[string]string{"zhihu_cookie": ""}}
	cred := service.NewSiteCredentialService(settingsRepo,
		service.WithSiteCredentialPluginHost(host),
	)
	require.Equal(t, "z_c0=legacy", cred.GetCookie(ctx, "zhihu"))

	// 统一层已有凭证时优先统一层；插件清空不影响它。
	require.NoError(t, settingsRepo.Set(ctx, "site.zhihu.credentials", `{"cookie":"z_c0=system"}`))
	require.Equal(t, "z_c0=system", cred.GetCookie(ctx, "zhihu"))
}
