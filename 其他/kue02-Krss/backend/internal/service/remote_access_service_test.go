package service_test

import (
	"context"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/service"
)

// fakeRemoteGrantRepo 最小授权仓储（只供 RemoteAccessList 的授权判断读 List）。
type fakeRemoteGrantRepo struct {
	rows map[string][]repository.PluginGrant
}

func (f *fakeRemoteGrantRepo) List(_ context.Context, id string) ([]repository.PluginGrant, error) {
	return f.rows[id], nil
}
func (f *fakeRemoteGrantRepo) ListAll(context.Context) ([]repository.PluginGrant, error) {
	return nil, nil
}
func (f *fakeRemoteGrantRepo) Sync(_ context.Context, id string, rows []repository.PluginGrant) error {
	f.rows[id] = rows
	return nil
}
func (f *fakeRemoteGrantRepo) SyncWithConsent(_ context.Context, id string, rows []repository.PluginGrant, _ *string) error {
	f.rows[id] = rows
	return nil
}
func (f *fakeRemoteGrantRepo) DeleteAll(_ context.Context, id string) (int64, error) {
	delete(f.rows, id)
	return 0, nil
}
func (f *fakeRemoteGrantRepo) SetConsent(context.Context, string, string) error   { return nil }
func (f *fakeRemoteGrantRepo) GetConsent(context.Context, string) (string, error) { return "", nil }
func (f *fakeRemoteGrantRepo) States(context.Context) ([]repository.PluginGrantState, error) {
	return nil, nil
}

// fakeRemotePlugin 一个实现 RemoteAccessProvider 的测试插件。
type fakeRemotePlugin struct {
	meta   plugin.Meta
	status plugin.RemoteAccessStatus
	panic  bool
	slow   bool // 等到 ctx 取消再返回（模拟超时）
}

func (f *fakeRemotePlugin) Meta() plugin.Meta                          { return f.meta }
func (f *fakeRemotePlugin) Actions() []plugin.Action                   { return nil }
func (f *fakeRemotePlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (f *fakeRemotePlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (f *fakeRemotePlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }

func (f *fakeRemotePlugin) RemoteAccess(ctx context.Context) plugin.RemoteAccessStatus {
	if f.panic {
		panic("boom: remote provider panic")
	}
	if f.slow {
		<-ctx.Done()
		return plugin.RemoteAccessStatus{State: plugin.RemoteAccessStateError, Message: "等待隧道状态超时"}
	}
	return f.status
}

func newRemoteTestService(reg *plugin.Registry, grants repository.PluginGrantRepository) service.PluginService {
	return service.NewPluginService(reg, newFakePluginRepo(), newSettingsStub(),
		service.WithPluginGrantRepo(grants))
}

// grantRow 一条 capability 授权行。
func grantRow(pluginID, value string) repository.PluginGrant {
	return repository.PluginGrant{PluginID: pluginID, Kind: repository.PluginGrantKindCapability, Value: value}
}

func registerRemotePlugin(t *testing.T, reg *plugin.Registry, p *fakeRemotePlugin, enabled bool) {
	t.Helper()
	require.NoError(t, reg.Register(p))
	reg.SetEnabled(p.meta.ID, enabled)
}

func TestRemoteAccessList_StatesDisabledUnauthorized(t *testing.T) {
	reg := plugin.NewRegistry()
	grants := &fakeRemoteGrantRepo{rows: map[string][]repository.PluginGrant{}}

	// 未启用：不查隧道，状态 disabled。
	disabled := &fakeRemotePlugin{meta: plugin.Meta{ID: "ext-disabled", Name: "停用隧道", Permissions: []string{plugin.PermissionRemoteAccess}}}
	registerRemotePlugin(t, reg, disabled, false)

	// 已启用但未授权：状态 unauthorized。
	unauth := &fakeRemotePlugin{meta: plugin.Meta{ID: "ext-unauth", Name: "未授权隧道", Permissions: []string{plugin.PermissionRemoteAccess}}}
	registerRemotePlugin(t, reg, unauth, true)

	svc := newRemoteTestService(reg, grants)
	result, err := svc.RemoteAccessList(context.Background())
	require.NoError(t, err)
	require.Len(t, result.Items, 2)

	byID := map[string]service.RemoteAccessItem{}
	for _, it := range result.Items {
		byID[it.PluginID] = it
	}

	d := byID["ext-disabled"]
	require.Equal(t, "disabled", d.State)
	require.False(t, d.Enabled)
	require.NotEmpty(t, d.Message)
	require.Empty(t, d.Endpoints)

	u := byID["ext-unauth"]
	require.Equal(t, "unauthorized", u.State)
	require.True(t, u.Enabled)
	require.False(t, u.Granted)
	require.NotEmpty(t, u.Message)
	require.Empty(t, u.Endpoints)
}

func TestRemoteAccessList_RunningErrorPassthrough(t *testing.T) {
	reg := plugin.NewRegistry()
	grants := &fakeRemoteGrantRepo{rows: map[string][]repository.PluginGrant{
		"ext-running": {grantRow("ext-running", plugin.PermissionRemoteAccess)},
		"ext-error":   {grantRow("ext-error", plugin.PermissionRemoteAccess)},
	}}

	running := &fakeRemotePlugin{
		meta: plugin.Meta{ID: "ext-running", Name: "运行中隧道", Version: "1.2.0", Permissions: []string{plugin.PermissionRemoteAccess}},
		status: plugin.RemoteAccessStatus{
			State:   plugin.RemoteAccessStateRunning,
			Message: "隧道已连接",
			Endpoints: []plugin.RemoteAccessEndpoint{{
				Label: "临时隧道", URL: "https://example.trycloudflare.com", Kind: plugin.RemoteAccessKindPublic,
			}},
		},
	}
	registerRemotePlugin(t, reg, running, true)

	errored := &fakeRemotePlugin{
		meta:   plugin.Meta{ID: "ext-error", Name: "出错隧道", Permissions: []string{plugin.PermissionRemoteAccess}},
		status: plugin.RemoteAccessStatus{State: plugin.RemoteAccessStateError, Message: "cloudflared 退出码 1"},
	}
	registerRemotePlugin(t, reg, errored, true)

	svc := newRemoteTestService(reg, grants)
	result, err := svc.RemoteAccessList(context.Background())
	require.NoError(t, err)
	require.Len(t, result.Items, 2)

	byID := map[string]service.RemoteAccessItem{}
	for _, it := range result.Items {
		byID[it.PluginID] = it
	}

	r := byID["ext-running"]
	require.Equal(t, plugin.RemoteAccessStateRunning, r.State)
	require.True(t, r.Enabled)
	require.True(t, r.Granted)
	require.Equal(t, "1.2.0", r.Version)
	require.Equal(t, "隧道已连接", r.Message)
	require.Len(t, r.Endpoints, 1)
	require.Equal(t, "https://example.trycloudflare.com", r.Endpoints[0].URL)

	e := byID["ext-error"]
	require.Equal(t, plugin.RemoteAccessStateError, e.State)
	require.Equal(t, "cloudflared 退出码 1", e.Message)
}

func TestRemoteAccessList_TimeoutAndPanicDegrade(t *testing.T) {
	oldTimeout := service.RemoteAccessCallTimeoutForTest()
	service.SetRemoteAccessCallTimeoutForTest(50 * time.Millisecond)
	defer service.SetRemoteAccessCallTimeoutForTest(oldTimeout)

	reg := plugin.NewRegistry()
	grants := &fakeRemoteGrantRepo{rows: map[string][]repository.PluginGrant{
		"ext-slow":  {grantRow("ext-slow", plugin.PermissionRemoteAccess)},
		"ext-panic": {grantRow("ext-panic", plugin.PermissionRemoteAccess)},
	}}

	slow := &fakeRemotePlugin{meta: plugin.Meta{ID: "ext-slow", Name: "慢隧道", Permissions: []string{plugin.PermissionRemoteAccess}}, slow: true}
	registerRemotePlugin(t, reg, slow, true)

	panicked := &fakeRemotePlugin{meta: plugin.Meta{ID: "ext-panic", Name: "崩溃隧道", Permissions: []string{plugin.PermissionRemoteAccess}}, panic: true}
	registerRemotePlugin(t, reg, panicked, true)

	svc := newRemoteTestService(reg, grants)
	result, err := svc.RemoteAccessList(context.Background())
	require.NoError(t, err)
	require.Len(t, result.Items, 2)

	byID := map[string]service.RemoteAccessItem{}
	for _, it := range result.Items {
		byID[it.PluginID] = it
	}

	s := byID["ext-slow"]
	require.Equal(t, plugin.RemoteAccessStateError, s.State)
	require.NotEmpty(t, s.Message)

	p := byID["ext-panic"]
	require.Equal(t, plugin.RemoteAccessStateError, p.State)
	require.Contains(t, p.Error, "boom")
}

func TestRemoteAccessList_NoGrantRepoDeclarationPasses(t *testing.T) {
	reg := plugin.NewRegistry()
	// 无授权仓储：沿用既有「声明即放行」口径，非内置插件视为已授权。
	running := &fakeRemotePlugin{
		meta:   plugin.Meta{ID: "ext-norepo", Name: "无仓储隧道", Permissions: []string{plugin.PermissionRemoteAccess}},
		status: plugin.RemoteAccessStatus{State: plugin.RemoteAccessStateRunning},
	}
	registerRemotePlugin(t, reg, running, true)

	svc := service.NewPluginService(reg, newFakePluginRepo(), newSettingsStub())
	result, err := svc.RemoteAccessList(context.Background())
	require.NoError(t, err)
	require.Len(t, result.Items, 1)
	require.Equal(t, plugin.RemoteAccessStateRunning, result.Items[0].State)
	require.True(t, result.Items[0].Granted)
}

func TestRemoteAccessList_SortedByPluginID(t *testing.T) {
	reg := plugin.NewRegistry()
	grants := &fakeRemoteGrantRepo{rows: map[string][]repository.PluginGrant{}}
	for _, id := range []string{"zeta", "alpha", "middle"} {
		p := &fakeRemotePlugin{meta: plugin.Meta{ID: id, Permissions: []string{plugin.PermissionRemoteAccess}}}
		registerRemotePlugin(t, reg, p, false)
	}

	svc := newRemoteTestService(reg, grants)
	result, err := svc.RemoteAccessList(context.Background())
	require.NoError(t, err)
	require.Len(t, result.Items, 3)
	require.Equal(t, []string{"alpha", "middle", "zeta"}, []string{
		result.Items[0].PluginID, result.Items[1].PluginID, result.Items[2].PluginID,
	})
}
