package service_test

import (
	"context"
	"sort"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/service"
)

// fakeNetHostRepo 内存版用户主机仓储（service 用例只验校验/错误翻译/上限，不验 SQL）。
type fakeNetHostRepo struct {
	rows   map[string][]string
	quota  int
	delAll int
}

func newFakeNetHostRepo() *fakeNetHostRepo {
	return &fakeNetHostRepo{rows: map[string][]string{}}
}

func (r *fakeNetHostRepo) List(_ context.Context, pluginID string) ([]string, error) {
	out := append([]string(nil), r.rows[pluginID]...)
	sort.Strings(out)
	return out, nil
}

func (r *fakeNetHostRepo) Add(_ context.Context, pluginID, origin string) error {
	for _, h := range r.rows[pluginID] {
		if h == origin {
			return nil
		}
	}
	r.rows[pluginID] = append(r.rows[pluginID], origin)
	return nil
}

func (r *fakeNetHostRepo) Remove(_ context.Context, pluginID, origin string) error {
	cur := r.rows[pluginID]
	for i, h := range cur {
		if h == origin {
			r.rows[pluginID] = append(cur[:i:i], cur[i+1:]...)
			return nil
		}
	}
	return repository.ErrNotFound
}

func (r *fakeNetHostRepo) DeleteAll(_ context.Context, pluginID string) (int64, error) {
	n := int64(len(r.rows[pluginID]))
	delete(r.rows, pluginID)
	r.delAll++
	return n, nil
}

func (r *fakeNetHostRepo) Count(_ context.Context, pluginID string) (int, error) {
	if r.quota > 0 {
		return r.quota, nil
	}
	return len(r.rows[pluginID]), nil
}

// netHostsOps 与 handler 同口径：用户主机读写能力不进 PluginService 接口，测试里按类型断言取。
type netHostsOps interface {
	NetHosts(ctx context.Context, pluginID string) (service.PluginNetHostsResult, error)
	AddNetHost(ctx context.Context, pluginID, origin string) (service.PluginNetHostsResult, error)
	RemoveNetHost(ctx context.Context, pluginID, origin string) (service.PluginNetHostsResult, error)
}

// newNetHostsService 起一个注册了 network 插件的真注册表 + 真 service（用户主机仓储用内存假件）。
func newNetHostsService(t *testing.T, perms []string) (netHostsOps, *fakeNetHostRepo) {
	t.Helper()
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(netPlugin{meta: plugin.Meta{
		ID: "probe", Name: "probe", Permissions: perms,
		Network: &plugin.NetworkConfig{Hosts: []string{"bilibili.com"}},
	}}))
	repo := newFakeNetHostRepo()
	svc := service.NewPluginService(reg, newFakePluginRepo(), nil, service.WithPluginNetHostRepo(repo))
	return svc.(netHostsOps), repo
}

func TestNetHosts_ListDeclaredAndUser(t *testing.T) {
	svc, repo := newNetHostsService(t, []string{plugin.PermissionNetwork})
	ctx := context.Background()

	require.NoError(t, repo.Add(ctx, "probe", "https://self.example.com"))

	result, err := svc.NetHosts(ctx, "probe")
	require.NoError(t, err)
	require.Equal(t, []string{"bilibili.com"}, result.DeclaredHosts)
	require.Equal(t, []string{"https://self.example.com"}, result.UserHosts)
}

func TestNetHosts_AddValidAndIdempotent(t *testing.T) {
	svc, repo := newNetHostsService(t, []string{plugin.PermissionNetwork})
	ctx := context.Background()

	result, err := svc.AddNetHost(ctx, "probe", "https://self.example.com:8443")
	require.NoError(t, err)
	require.Equal(t, []string{"https://self.example.com:8443"}, result.UserHosts)

	// 重复添加幂等，不新增行。
	result, err = svc.AddNetHost(ctx, "probe", "https://self.example.com:8443")
	require.NoError(t, err)
	require.Len(t, result.UserHosts, 1)
	require.Len(t, repo.rows["probe"], 1)
}

func TestNetHosts_AddInvalidOriginRejected(t *testing.T) {
	svc, _ := newNetHostsService(t, []string{plugin.PermissionNetwork})
	ctx := context.Background()

	for _, bad := range []string{
		"ftp://example.com", "http://user:pass@example.com", "http://*.example.com",
		"http://example.com/x", "http://example.com?q=1", "not-a-url",
	} {
		_, err := svc.AddNetHost(ctx, "probe", bad)
		require.ErrorIs(t, err, service.ErrInvalid, "origin %q 应判 400", bad)
	}
}

func TestNetHosts_AddWithoutNetworkPermissionRejected(t *testing.T) {
	svc, _ := newNetHostsService(t, []string{plugin.PermissionUICustom})
	_, err := svc.AddNetHost(context.Background(), "probe", "https://self.example.com")
	require.ErrorIs(t, err, service.ErrInvalid)
}

func TestNetHosts_AddUnknownPluginRejectedAsInvalid(t *testing.T) {
	svc, _ := newNetHostsService(t, []string{plugin.PermissionNetwork})
	_, err := svc.AddNetHost(context.Background(), "ghost", "https://self.example.com")
	// 计划 §2.5：新增主机时插件不存在按 400（ErrInvalid）处理。
	require.ErrorIs(t, err, service.ErrInvalid)
}

func TestNetHosts_RemoveIdempotent(t *testing.T) {
	svc, repo := newNetHostsService(t, []string{plugin.PermissionNetwork})
	ctx := context.Background()

	require.NoError(t, repo.Add(ctx, "probe", "https://self.example.com"))

	result, err := svc.RemoveNetHost(ctx, "probe", "https://self.example.com")
	require.NoError(t, err)
	require.Empty(t, result.UserHosts)

	// 删不存在的一条：幂等成功，不报错。
	result, err = svc.RemoveNetHost(ctx, "probe", "https://self.example.com")
	require.NoError(t, err)
	require.Empty(t, result.UserHosts)
}

func TestNetHosts_AddQuotaExceeded(t *testing.T) {
	svc, repo := newNetHostsService(t, []string{plugin.PermissionNetwork})
	repo.quota = repository.MaxPluginNetUserHosts
	_, err := svc.AddNetHost(context.Background(), "probe", "https://self.example.com")
	require.ErrorIs(t, err, service.ErrPluginNetHostQuota)
}
