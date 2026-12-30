package service_test

import (
	"context"
	"strings"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

// fakePublicPlugin 进程内假插件：只用于验证 public:http 匹配/授权/转发，不涉及真实进程。
type fakePublicPlugin struct {
	meta  plugin.Meta
	serve func(context.Context, plugin.PublicHTTPRequest) (plugin.PublicHTTPResponse, error)
}

func (f *fakePublicPlugin) Meta() plugin.Meta                          { return f.meta }
func (f *fakePublicPlugin) Actions() []plugin.Action                   { return nil }
func (f *fakePublicPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (f *fakePublicPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (f *fakePublicPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }
func (f *fakePublicPlugin) ServePublic(ctx context.Context, req plugin.PublicHTTPRequest) (plugin.PublicHTTPResponse, error) {
	return f.serve(ctx, req)
}

type publicHTTPService interface {
	MatchPublicRoute(path string) (service.PluginPublicRouteMatch, bool)
	ServePublic(ctx context.Context, pluginID string, req plugin.PublicHTTPRequest) (plugin.PublicHTTPResponse, error)
}

func grantTestPermissions(t *testing.T, repo repository.PluginGrantRepository, pluginID string, perms ...string) {
	t.Helper()
	rows := make([]repository.PluginGrant, 0, len(perms))
	for _, perm := range perms {
		rows = append(rows, repository.PluginGrant{
			PluginID: pluginID,
			Kind:     repository.PluginGrantKindCapability,
			Value:    perm,
			Source:   repository.PluginGrantSourceUser,
		})
	}
	require.NoError(t, repo.Sync(context.Background(), pluginID, rows))
}

func newPublicTestService(t *testing.T, p plugin.Plugin) (publicHTTPService, *plugin.Registry, repository.PluginGrantRepository) {
	t.Helper()
	db := testutil.NewTestDB(t)
	grantRepo := repository.NewPluginGrantRepository(db)
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(p))
	svc := service.NewPluginService(reg, newFakePluginRepo(), newSettingsStub(), service.WithPluginGrantRepo(grantRepo))
	pub, ok := svc.(publicHTTPService)
	require.True(t, ok, "PluginService 应实现公开路由服务接口")
	return pub, reg, grantRepo
}

func TestPluginPublicRoute_MatchByManifestPrefixAndLongestWins(t *testing.T) {
	svc, _, _ := newPublicTestService(t, &fakePublicPlugin{
		meta: plugin.Meta{ID: "pub", Permissions: []string{plugin.PermissionPublicHTTP}, PublicRoutes: []plugin.PublicRoute{{Prefix: "/share"}, {Prefix: "/share/extra"}}},
		serve: func(context.Context, plugin.PublicHTTPRequest) (plugin.PublicHTTPResponse, error) {
			return plugin.PublicHTTPResponse{Status: 200}, nil
		},
	})
	match, ok := svc.MatchPublicRoute("/share/extra/a")
	require.True(t, ok)
	require.Equal(t, "pub", match.PluginID)
	require.Equal(t, "/share/extra", match.Prefix)

	_, ok = svc.MatchPublicRoute("/shares")
	require.False(t, ok, "前缀按路径段匹配，/shares 不命中 /share")

	_, ok = svc.MatchPublicRoute("/")
	require.False(t, ok)
}

func TestPluginPublicRoute_RequiresEnableAndGrant(t *testing.T) {
	var got plugin.PublicHTTPRequest
	p := &fakePublicPlugin{
		meta: plugin.Meta{
			ID:           "pub",
			Permissions:  []string{plugin.PermissionPublicHTTP},
			PublicRoutes: []plugin.PublicRoute{{Prefix: "/share"}},
		},
		serve: func(_ context.Context, req plugin.PublicHTTPRequest) (plugin.PublicHTTPResponse, error) {
			got = req
			return plugin.PublicHTTPResponse{Status: 200, ContentType: "text/html; charset=utf-8", Body: []byte("ok")}, nil
		},
	}
	svc, reg, grants := newPublicTestService(t, p)
	ctx := context.Background()

	// 声明了 public:http 但用户未授权 → 403 错误。
	_, err := svc.ServePublic(ctx, "pub", plugin.PublicHTTPRequest{Method: "GET", Path: "/t/abc"})
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)

	// 授权后可转发，并原样带上请求字段。
	grantTestPermissions(t, grants, "pub", plugin.PermissionPublicHTTP)
	resp, err := svc.ServePublic(ctx, "pub", plugin.PublicHTTPRequest{
		Method: "GET", Path: "/t/abc", Query: "x=1", BaseURL: "https://example.test",
	})
	require.NoError(t, err)
	require.Equal(t, 200, resp.Status)
	require.Equal(t, "ok", string(resp.Body))
	require.Equal(t, "/t/abc", got.Path)
	require.Equal(t, "x=1", got.Query)
	require.Equal(t, "https://example.test", got.BaseURL)

	// 停用后匹配仍命中（不能落进 SPA 200），但转发被拒。
	require.True(t, reg.SetEnabled("pub", false))
	match, ok := svc.MatchPublicRoute("/share/t/abc")
	require.True(t, ok, "停用插件仍命中公开前缀，交 handler 返回 404")
	require.Equal(t, "pub", match.PluginID)
	_, err = svc.ServePublic(ctx, "pub", plugin.PublicHTTPRequest{Method: "GET", Path: "/t/abc"})
	require.ErrorIs(t, err, service.ErrPluginDisabled)

	// 未注册的插件 id。
	_, err = svc.ServePublic(ctx, "ghost", plugin.PublicHTTPRequest{Method: "GET", Path: "/"})
	require.ErrorIs(t, err, service.ErrPluginNotFound)
}

func TestPluginPublicRoute_ProviderAndResponseGuards(t *testing.T) {
	// 未实现 PublicHTTPProvider：即使声明并授权也返回 unsupported。
	noProvider, _, grantsNo := newPublicTestService(t, fakePluginWithAction{
		action: fakeAction{id: "noop"},
		meta: plugin.Meta{
			ID:           "nop",
			Permissions:  []string{plugin.PermissionPublicHTTP},
			PublicRoutes: []plugin.PublicRoute{{Prefix: "/nop"}},
		},
	})
	grantTestPermissions(t, grantsNo, "nop", plugin.PermissionPublicHTTP)
	_, err := noProvider.ServePublic(context.Background(), "nop", plugin.PublicHTTPRequest{Method: "GET", Path: "/"})
	require.ErrorIs(t, err, service.ErrPluginPublicHTTPUnsupported)

	// 响应体超过 4MiB 拒绝；非法状态码拒绝；0 状态码归一为 200。
	big, _, grantsBig := newPublicTestService(t, &fakePublicPlugin{
		meta: plugin.Meta{ID: "big", Permissions: []string{plugin.PermissionPublicHTTP}, PublicRoutes: []plugin.PublicRoute{{Prefix: "/big"}}},
		serve: func(context.Context, plugin.PublicHTTPRequest) (plugin.PublicHTTPResponse, error) {
			return plugin.PublicHTTPResponse{Status: 200, Body: []byte(strings.Repeat("a", (4<<20)+1))}, nil
		},
	})
	grantTestPermissions(t, grantsBig, "big", plugin.PermissionPublicHTTP)
	_, err = big.ServePublic(context.Background(), "big", plugin.PublicHTTPRequest{Method: "GET", Path: "/"})
	require.ErrorIs(t, err, service.ErrPluginPublicHTTPResponseTooLarge)

	badStatus, _, grantsBad := newPublicTestService(t, &fakePublicPlugin{
		meta: plugin.Meta{ID: "bad", Permissions: []string{plugin.PermissionPublicHTTP}, PublicRoutes: []plugin.PublicRoute{{Prefix: "/bad"}}},
		serve: func(context.Context, plugin.PublicHTTPRequest) (plugin.PublicHTTPResponse, error) {
			return plugin.PublicHTTPResponse{Status: 999}, nil
		},
	})
	grantTestPermissions(t, grantsBad, "bad", plugin.PermissionPublicHTTP)
	_, err = badStatus.ServePublic(context.Background(), "bad", plugin.PublicHTTPRequest{Method: "GET", Path: "/"})
	require.ErrorIs(t, err, service.ErrPluginPublicHTTPUnsupported)

	zero, _, grantsZero := newPublicTestService(t, &fakePublicPlugin{
		meta: plugin.Meta{ID: "zero", Permissions: []string{plugin.PermissionPublicHTTP}, PublicRoutes: []plugin.PublicRoute{{Prefix: "/zero"}}},
		serve: func(context.Context, plugin.PublicHTTPRequest) (plugin.PublicHTTPResponse, error) {
			return plugin.PublicHTTPResponse{Body: []byte("hi")}, nil
		},
	})
	grantTestPermissions(t, grantsZero, "zero", plugin.PermissionPublicHTTP)
	resp, err := zero.ServePublic(context.Background(), "zero", plugin.PublicHTTPRequest{Method: "GET", Path: "/"})
	require.NoError(t, err)
	require.Equal(t, 200, resp.Status)

	// 4MiB 边界本身允许。
	exact, _, grantsExact := newPublicTestService(t, &fakePublicPlugin{
		meta: plugin.Meta{ID: "exact", Permissions: []string{plugin.PermissionPublicHTTP}, PublicRoutes: []plugin.PublicRoute{{Prefix: "/exact"}}},
		serve: func(context.Context, plugin.PublicHTTPRequest) (plugin.PublicHTTPResponse, error) {
			return plugin.PublicHTTPResponse{Status: 200, Body: []byte(strings.Repeat("b", 4<<20))}, nil
		},
	})
	grantTestPermissions(t, grantsExact, "exact", plugin.PermissionPublicHTTP)
	resp, err = exact.ServePublic(context.Background(), "exact", plugin.PublicHTTPRequest{Method: "GET", Path: "/"})
	require.NoError(t, err)
	require.Len(t, resp.Body, 4<<20)
}
