package service_test

import (
	"context"
	"net/url"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

// originalSiteStub 测试用：实现 OriginalSiteRenderer 的最小插件。
type originalSiteStub struct {
	id         string
	match      func(u *url.URL) bool
	panics     bool
	calls      *int
	matchCalls *int
	builtin    bool
	replaces   []string
}

func (p *originalSiteStub) Meta() plugin.Meta {
	return plugin.Meta{ID: p.id, Builtin: p.builtin, Replaces: p.replaces}
}
func (p *originalSiteStub) Actions() []plugin.Action                   { return nil }
func (p *originalSiteStub) SettingsSections() []plugin.SettingsSection { return nil }
func (p *originalSiteStub) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p *originalSiteStub) FetchClassifiers() []plugin.FetchClassifier { return nil }
func (p *originalSiteStub) ID() string                                 { return p.id }
func (p *originalSiteStub) MatchOriginalSite(_ context.Context, u *url.URL) bool {
	if p.calls != nil {
		*p.calls++
	}
	if p.matchCalls != nil {
		*p.matchCalls++
	}
	if p.panics {
		panic("boom")
	}
	return p.match != nil && p.match(u)
}
func (p *originalSiteStub) RenderOriginalSite(context.Context, *url.URL, []byte) (string, error) {
	return "", nil
}

func newOriginalSiteFixture(t *testing.T, plugins ...*originalSiteStub) service.PluginService {
	t.Helper()
	return newOriginalSiteFixtureWithGrants(t, nil, plugins...)
}

// newOriginalSiteFixtureWithGrants 接上真实授权仓储（可选）；grants 为 nil 时退回「声明即放行」旧行为。
func newOriginalSiteFixtureWithGrants(t *testing.T, grantRepo repository.PluginGrantRepository, plugins ...*originalSiteStub) service.PluginService {
	t.Helper()
	reg := plugin.NewRegistry()
	for _, p := range plugins {
		require.NoError(t, reg.Register(p))
	}
	opts := []service.PluginServiceOption{}
	if grantRepo != nil {
		opts = append(opts, service.WithPluginGrantRepo(grantRepo))
	}
	return service.NewPluginService(reg, newFakePluginRepo(), newSettingsStub(), opts...)
}

func matchOriginalSite(t *testing.T, svc service.PluginService, raw string) (string, bool) {
	t.Helper()
	m, ok := svc.(service.OriginalSiteMatcher)
	require.True(t, ok, "PluginService 必须实现 OriginalSiteMatcher")
	return m.OriginalSiteMatch(context.Background(), raw)
}

func TestOriginalSiteMatch_HitsMatchingPlugin(t *testing.T) {
	svc := newOriginalSiteFixture(t, &originalSiteStub{
		id: "wechatread",
		match: func(u *url.URL) bool {
			return u.Host == "mp.weixin.qq.com"
		},
	})

	pluginID, matched := matchOriginalSite(t, svc, "https://mp.weixin.qq.com/s/abc?__biz=xyz")
	require.True(t, matched)
	require.Equal(t, "wechatread", pluginID)
}

func TestOriginalSiteMatch_NoMatch(t *testing.T) {
	svc := newOriginalSiteFixture(t, &originalSiteStub{
		id: "other-read",
		match: func(u *url.URL) bool {
			return u.Host == "example.com"
		},
	})

	pluginID, matched := matchOriginalSite(t, svc, "https://news.example.org/article/1")
	require.False(t, matched)
	require.Empty(t, pluginID)
}

func TestOriginalSiteMatch_InvalidURL(t *testing.T) {
	svc := newOriginalSiteFixture(t, &originalSiteStub{
		id: "wechatread",
		match: func(u *url.URL) bool {
			return u.Host == "mp.weixin.qq.com"
		},
	})

	for _, raw := range []string{"", "   ", "not a url", "ftp://mp.weixin.qq.com/x", "https://", "mp.weixin.qq.com/abc"} {
		pluginID, matched := matchOriginalSite(t, svc, raw)
		require.False(t, matched, "输入 %q 应未命中", raw)
		require.Empty(t, pluginID)
	}
}

func TestOriginalSiteMatch_DisabledPluginSkipped(t *testing.T) {
	ctx := context.Background()
	p := &originalSiteStub{
		id: "off-read",
		match: func(u *url.URL) bool {
			return u.Host == "mp.weixin.qq.com"
		},
	}
	svc := newOriginalSiteFixture(t, p)
	_, err := svc.SetEnabled(ctx, "off-read", false)
	require.NoError(t, err)

	pluginID, matched := matchOriginalSite(t, svc, "https://mp.weixin.qq.com/s/abc")
	require.False(t, matched)
	require.Empty(t, pluginID)
}

func TestOriginalSiteMatch_RegistryOrderWins(t *testing.T) {
	var firstCalls, secondCalls int
	// 注册表按插件 id 排序：a-first 应排在 b-first 之前，首个命中即返回。
	svc := newOriginalSiteFixture(t,
		&originalSiteStub{id: "b-first", match: func(u *url.URL) bool { return true }, calls: &secondCalls},
		&originalSiteStub{id: "a-first", match: func(u *url.URL) bool { return true }, calls: &firstCalls},
	)

	pluginID, matched := matchOriginalSite(t, svc, "https://example.com/post/1")
	require.True(t, matched)
	require.Equal(t, "a-first", pluginID)
	require.Equal(t, 1, firstCalls)
	require.Zero(t, secondCalls)
}

func TestOriginalSiteMatch_PanicIsolated(t *testing.T) {
	svc := newOriginalSiteFixture(t,
		&originalSiteStub{id: "zzz-panicky", match: func(u *url.URL) bool { return true }, panics: true},
		&originalSiteStub{id: "a-rescue", match: func(u *url.URL) bool { return true }},
	)

	pluginID, matched := matchOriginalSite(t, svc, "https://example.com/post/1")
	require.True(t, matched)
	require.Equal(t, "a-rescue", pluginID)
}

// TestOriginalSiteMatch_ReplaceGateDenied 声明了 core.readability 但未授权：插件不被询问、不 matched=true。
func TestOriginalSiteMatch_ReplaceGateDenied(t *testing.T) {
	grantRepo := repository.NewPluginGrantRepository(testutil.NewTestDB(t))
	var matchCalls int
	stub := &originalSiteStub{
		id:         "wechatread",
		replaces:   []string{plugin.CoreReadability},
		match:      func(u *url.URL) bool { return true },
		matchCalls: &matchCalls,
	}
	svc := newOriginalSiteFixtureWithGrants(t, grantRepo, stub)

	pluginID, matched := matchOriginalSite(t, svc, "https://mp.weixin.qq.com/s/abc")
	require.False(t, matched)
	require.Empty(t, pluginID)
	require.Zero(t, matchCalls, "未授权插件不该被询问 MatchOriginalSite")
}

// TestOriginalSiteMatch_ReplaceGranted 授权 core.readability 后，原文接管链路正常命中。
func TestOriginalSiteMatch_ReplaceGranted(t *testing.T) {
	grantRepo := repository.NewPluginGrantRepository(testutil.NewTestDB(t))
	ctx := context.Background()
	require.NoError(t, grantRepo.Sync(ctx, "wechatread", []repository.PluginGrant{{
		PluginID:  "wechatread",
		Kind:      repository.PluginGrantKindReplace,
		Value:     plugin.CoreReadability,
		Source:    repository.PluginGrantSourceUser,
		GrantedAt: "2026-01-01T00:00:00Z",
		GrantedBy: "user",
	}}))
	stub := &originalSiteStub{
		id:       "wechatread",
		replaces: []string{plugin.CoreReadability},
		match:    func(u *url.URL) bool { return true },
	}
	svc := newOriginalSiteFixtureWithGrants(t, grantRepo, stub)

	pluginID, matched := matchOriginalSite(t, svc, "https://mp.weixin.qq.com/s/abc")
	require.True(t, matched)
	require.Equal(t, "wechatread", pluginID)
}

// TestOriginalSiteMatch_LegacyUndeclaredPasses 未声明 replaces 的既有插件：即使接了授权仓储也不被门禁拦。
func TestOriginalSiteMatch_LegacyUndeclaredPasses(t *testing.T) {
	grantRepo := repository.NewPluginGrantRepository(testutil.NewTestDB(t))
	stub := &originalSiteStub{id: "old-renderer", match: func(u *url.URL) bool { return true }}
	svc := newOriginalSiteFixtureWithGrants(t, grantRepo, stub)

	pluginID, matched := matchOriginalSite(t, svc, "https://example.com/post/1")
	require.True(t, matched)
	require.Equal(t, "old-renderer", pluginID)
}

// TestOriginalSiteMatch_BuiltinPasses 内置插件视为已授权，不被门禁拦。
func TestOriginalSiteMatch_BuiltinPasses(t *testing.T) {
	grantRepo := repository.NewPluginGrantRepository(testutil.NewTestDB(t))
	stub := &originalSiteStub{
		id:      "builtin-renderer",
		builtin: true,
		match:   func(u *url.URL) bool { return true },
	}
	svc := newOriginalSiteFixtureWithGrants(t, grantRepo, stub)

	pluginID, matched := matchOriginalSite(t, svc, "https://example.com/post/1")
	require.True(t, matched)
	require.Equal(t, "builtin-renderer", pluginID)
}
