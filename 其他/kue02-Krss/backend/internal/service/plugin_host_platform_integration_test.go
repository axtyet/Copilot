package service_test

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/mock"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
	"krss/backend/pkg/network"
)

// ---- 生命周期：走真实 SetEnabled 链路 ----

type lifecycleTestPlugin struct {
	meta plugin.Meta
	mu   sync.Mutex
	evs  []plugin.LifecycleEvent
	// onEvent 可在钩子执行时观察宿主状态（例如 disable 必须发生在注册表摘除之前）。
	onEvent func(ev plugin.LifecycleEvent)
}

func (p *lifecycleTestPlugin) Meta() plugin.Meta                          { return p.meta }
func (p *lifecycleTestPlugin) Actions() []plugin.Action                   { return nil }
func (p *lifecycleTestPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p *lifecycleTestPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p *lifecycleTestPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }
func (p *lifecycleTestPlugin) HandleLifecycle(_ context.Context, ev plugin.LifecycleEvent) error {
	p.mu.Lock()
	p.evs = append(p.evs, ev)
	cb := p.onEvent
	p.mu.Unlock()
	if cb != nil {
		cb(ev)
	}
	return nil
}
func (p *lifecycleTestPlugin) events() []plugin.LifecycleEvent {
	p.mu.Lock()
	defer p.mu.Unlock()
	return append([]plugin.LifecycleEvent(nil), p.evs...)
}

// TestSetEnabled_DispatchesLifecycleHooks 走 service.SetEnabled 真链路：
// 停用派发 disable（且发生时插件仍在册）、首次启用 install、同版本再启用 enable、
// 版本变化后启用 upgrade{from→to}。
func TestSetEnabled_DispatchesLifecycleHooks(t *testing.T) {
	ctx := context.Background()
	reg := plugin.NewRegistry()
	repo := newFakePluginRepo()
	settings := newSettingsStub()
	impl := &lifecycleTestPlugin{meta: plugin.Meta{ID: "life", Name: "Life", Version: "1.0.0", Builtin: true}}
	require.NoError(t, reg.Register(impl))
	svc := service.NewPluginService(reg, repo, settings)
	_, err := svc.Catalog(ctx)
	require.NoError(t, err)

	var enabledDuringDisable bool
	impl.onEvent = func(ev plugin.LifecycleEvent) {
		if ev.Event == plugin.LifecycleEventDisable {
			enabledDuringDisable = reg.Enabled("life")
		}
	}

	// 初始 Catalog 把内置插件置为启用；停用时 disable 必须在摘除注册表前派发。
	_, err = svc.SetEnabled(ctx, "life", false)
	require.NoError(t, err)
	evs := impl.events()
	require.Len(t, evs, 1)
	require.Equal(t, plugin.LifecycleEventDisable, evs[0].Event)
	require.True(t, enabledDuringDisable, "disable 钩子执行时插件应仍处于启用态")
	require.Equal(t, "1.0.0", evs[0].ToVersion)

	// 首次启用 → install，写入版本记录。
	_, err = svc.SetEnabled(ctx, "life", true)
	require.NoError(t, err)
	evs = impl.events()
	require.Equal(t, plugin.LifecycleEventInstall, evs[len(evs)-1].Event)
	st, err := settings.Get(ctx, "plugin-lifecycle.life")
	require.NoError(t, err)
	require.NotNil(t, st)
	require.Equal(t, "1.0.0", st.Value)

	// 同版本再次启用 → enable。
	_, err = svc.SetEnabled(ctx, "life", false)
	require.NoError(t, err)
	_, err = svc.SetEnabled(ctx, "life", true)
	require.NoError(t, err)
	evs = impl.events()
	require.Equal(t, plugin.LifecycleEventEnable, evs[len(evs)-1].Event)

	// 版本变化后启用 → upgrade{1.0.0 → 1.1.0}。
	impl.meta.Version = "1.1.0"
	_, err = svc.SetEnabled(ctx, "life", false)
	require.NoError(t, err)
	_, err = svc.SetEnabled(ctx, "life", true)
	require.NoError(t, err)
	evs = impl.events()
	last := evs[len(evs)-1]
	require.Equal(t, plugin.LifecycleEventUpgrade, last.Event)
	require.Equal(t, "1.0.0", last.FromVersion)
	require.Equal(t, "1.1.0", last.ToVersion)
	st, err = settings.Get(ctx, "plugin-lifecycle.life")
	require.NoError(t, err)
	require.NotNil(t, st)
	require.Equal(t, "1.1.0", st.Value)
}

// ---- 持久数据目录：市场更新保留、卸载清理 ----

// TestPluginDataDir_SurvivesMarketUpdateAndRemovedOnUninstall 数据目录的核心承诺：
// 市场更新（归档旧目录、换新包）不丢插件数据；卸载后数据目录与生命周期记录一并清掉。
func TestPluginDataDir_SurvivesMarketUpdateAndRemovedOnUninstall(t *testing.T) {
	ctx := context.Background()
	pkg := pluginZip(t, "bark", "2.0.0")
	ts := marketServer(t, pkg, "bark", "2.0.0", "official", true)
	env := newMarketTestEnv(t, ts)

	seedOldPlugin(t, env, "bark", "1.0.0", nil)
	_, err := env.svc.Catalog(ctx)
	require.NoError(t, err)

	dataDir := env.host.DataDir("bark")
	require.NotEmpty(t, dataDir)
	require.NoError(t, os.MkdirAll(dataDir, 0o700))
	require.NoError(t, os.WriteFile(filepath.Join(dataDir, "state.txt"), []byte("kept"), 0o600))
	require.NoError(t, env.settings.Set(ctx, "plugin-lifecycle.bark", "1.0.0"))

	_, err = asMarket(t, env.svc).InstallFromMarket(ctx, "bark", "")
	require.NoError(t, err)
	got, err := os.ReadFile(filepath.Join(dataDir, "state.txt"))
	require.NoError(t, err, "市场更新后持久数据目录必须保留")
	require.Equal(t, "kept", string(got))

	_, err = env.svc.Uninstall(ctx, "bark")
	require.NoError(t, err)
	_, err = os.Stat(dataDir)
	require.True(t, os.IsNotExist(err), "卸载后数据目录必须删除")
	_, err = os.Stat(filepath.Join(env.pluginsDir, "bark"))
	require.True(t, os.IsNotExist(err), "卸载后插件目录必须删除")
	var ver *model.Setting
	ver, err = env.settings.Get(ctx, "plugin-lifecycle.bark")
	require.NoError(t, err)
	require.Nil(t, ver, "卸载后生命周期版本记录必须清理")
}

// ---- 诊断服务：汇总字段、日志尾部截断、隐私边界、授权读取失败 ----

type pluginDiagnosticsProvider interface {
	PluginDiagnostics(ctx context.Context, pluginID string) (*service.PluginDiagnostics, error)
}

// TestPluginDiagnostics_ServiceAggregatesAndRedacts 服务层黑盒验证：
// 磁盘 manifest 的版本/SDK/权限/替换项/主机进入诊断；数据目录占用与日志尾部 32KiB 截断；
// 结构化字段绝不包含设置值与凭证；不存在插件返回 ErrPluginNotFound。
func TestPluginDiagnostics_ServiceAggregatesAndRedacts(t *testing.T) {
	db := testutil.NewTestDB(t)
	pluginRepo := repository.NewPluginRepository(db)
	grantRepo := repository.NewPluginGrantRepository(db)
	settingsRepo := newSettingsStub()
	reg := plugin.NewRegistry()
	pluginsDir := shortTempDir(t)
	dataDir := shortTempDir(t)
	host := service.NewPluginHost(reg, pluginRepo, pluginsDir,
		service.WithPluginReadyTimeout(2*time.Second),
		service.WithPluginBackoff(10*time.Millisecond, 50*time.Millisecond),
		service.WithPluginStopGrace(50*time.Millisecond),
		service.WithPluginWrapperBinary(serverBinary(t)),
		service.WithPluginDataDir(dataDir),
	)
	t.Cleanup(host.Stop)
	svc := service.NewPluginService(reg, pluginRepo, settingsRepo,
		service.WithPluginHost(host),
		service.WithPluginGrantRepo(grantRepo),
	)
	ctx := context.Background()

	const id = "diag-ext"
	dir := filepath.Join(pluginsDir, id)
	require.NoError(t, os.MkdirAll(dir, 0o755))
	rawBin, err := os.ReadFile(pluginsrvBinary(t))
	require.NoError(t, err)
	require.NoError(t, os.WriteFile(filepath.Join(dir, id), rawBin, 0o755))
	manifest := `{"id":"diag-ext","name":"Diagnostics Ext","version":"1.2.3","transport":"http","entrypoint":"./diag-ext","sdkVersion":"0.1.5","permissions":["data","feeds:read"],"network":{"hosts":["example.com"]},"replaces":["core.readability"]}`
	require.NoError(t, os.WriteFile(filepath.Join(dir, "plugin.json"), []byte(manifest), 0o644))

	_, err = svc.Catalog(ctx)
	require.NoError(t, err)
	grantsSvc, ok := svc.(service.PluginGrantsService)
	require.True(t, ok)
	_, err = grantsSvc.SetPluginGrants(ctx, id, []string{"data", "feeds:read"}, []string{"example.com"}, []string{"core.readability"}, "user")
	require.NoError(t, err)

	// 设置里的敏感值不得进入诊断 JSON（外部插件设置本不走 DB，这里故意写入内部键验证筛选边界）。
	require.NoError(t, settingsRepo.Set(ctx, "plugin.diag-ext.apiKey", "SETTING-SECRET-VALUE"))
	// 数据目录占用。
	dd := host.DataDir(id)
	require.NotEmpty(t, dd)
	require.NoError(t, os.MkdirAll(dd, 0o700))
	require.NoError(t, os.WriteFile(filepath.Join(dd, "cache.bin"), []byte(strings.Repeat("a", 128)), 0o600))
	// 日志文件 > 32KiB：只返回末尾 32KiB 并标记截断。
	logContent := strings.Repeat("x", 40*1024) + "TAIL-MARK"
	require.NoError(t, os.WriteFile(filepath.Join(host.Dir(), id, "plugin.log"), []byte(logContent), 0o644))

	provider, ok := svc.(pluginDiagnosticsProvider)
	require.True(t, ok)
	diag, err := provider.PluginDiagnostics(ctx, id)
	require.NoError(t, err)
	require.NotEmpty(t, diag.GeneratedAt)
	require.NotEmpty(t, diag.HostVersion)
	require.NotEmpty(t, diag.SDKVersion)
	require.Equal(t, id, diag.Plugin.ID)
	require.Equal(t, "Diagnostics Ext", diag.Plugin.Name)
	require.Equal(t, "1.2.3", diag.Plugin.Version, "版本以磁盘 manifest 为准")
	require.Equal(t, "0.1.5", diag.Plugin.SDKVersion)
	require.False(t, diag.Plugin.Builtin)
	require.Equal(t, "http", diag.Plugin.Transport)
	require.Equal(t, "local", diag.Plugin.Tier)
	require.Equal(t, []string{"data", "feeds:read"}, diag.Permissions.Declared)
	require.Equal(t, []string{"data", "feeds:read"}, diag.Permissions.Granted)
	require.Empty(t, diag.Permissions.Missing)
	require.Equal(t, []string{"example.com"}, diag.Permissions.HostsDeclared)
	require.Equal(t, []string{"example.com"}, diag.Permissions.HostsGranted)
	require.Equal(t, []string{"core.readability"}, diag.Replaces.Declared)
	require.Equal(t, []string{"core.readability"}, diag.Replaces.Granted)
	require.Greater(t, diag.Storage.InstallSizeBytes, int64(0))
	require.Equal(t, int64(128), diag.Storage.DataDirBytes)
	require.True(t, diag.LogTruncated)
	require.LessOrEqual(t, len(diag.LogTail), 32*1024)
	require.Contains(t, diag.LogTail, "TAIL-MARK")
	require.NotContains(t, diag.LogTail, strings.Repeat("x", 40*1024))

	raw, err := json.Marshal(diag)
	require.NoError(t, err)
	require.NotContains(t, string(raw), "SETTING-SECRET-VALUE")
	require.NotContains(t, string(raw), "apiKey")
	require.NotContains(t, string(raw), "settings")

	_, err = provider.PluginDiagnostics(ctx, "ghost")
	require.ErrorIs(t, err, service.ErrPluginNotFound)
}

type errGrantRepo struct {
	repository.PluginGrantRepository
	err error
}

func (r errGrantRepo) List(context.Context, string) ([]repository.PluginGrant, error) {
	return nil, r.err
}

// TestPluginDiagnostics_GrantsReadErrorSurfaces 授权仓储读失败必须把错误抛给调用方，
// 不能静默降级成「未声明/未授权任何权限」误导排障。
func TestPluginDiagnostics_GrantsReadErrorSurfaces(t *testing.T) {
	ctx := context.Background()
	reg := plugin.NewRegistry()
	impl := &lifecycleTestPlugin{meta: plugin.Meta{
		ID: "diag-builtin", Name: "Diag Builtin", Version: "1.0.0", Builtin: true,
		Permissions: []string{"data"},
	}}
	require.NoError(t, reg.Register(impl))
	svc := service.NewPluginService(reg, newFakePluginRepo(), newSettingsStub(),
		service.WithPluginGrantRepo(errGrantRepo{err: errors.New("grants down")}),
	)
	provider, ok := svc.(pluginDiagnosticsProvider)
	require.True(t, ok)
	_, err := provider.PluginDiagnostics(ctx, "diag-builtin")
	require.Error(t, err)
	require.Contains(t, err.Error(), "grants down")
}

// ---- 事件发射：新订阅的 feed.created / entry.created 顺序与载荷脱敏 ----

type testEventPublisher struct {
	mu     sync.Mutex
	active bool
	events []plugin.Event
	raws   []string
}

func (p *testEventPublisher) Publish(name string, payload any) {
	p.mu.Lock()
	defer p.mu.Unlock()
	raw, _ := json.Marshal(payload)
	p.events = append(p.events, plugin.Event{Name: name, Payload: raw})
	p.raws = append(p.raws, string(raw))
}
func (p *testEventPublisher) Active() bool { return p.active }
func (p *testEventPublisher) take() ([]plugin.Event, []string) {
	p.mu.Lock()
	defer p.mu.Unlock()
	evs := append([]plugin.Event(nil), p.events...)
	raws := append([]string(nil), p.raws...)
	p.events, p.raws = nil, nil
	return evs, raws
}

func TestFeedService_AddEmitsFeedCreatedBeforeEntryCreatedAndSanitizes(t *testing.T) {
	pub := &testEventPublisher{active: true}
	service.SetPluginEventBus(pub)
	t.Cleanup(func() { service.SetPluginEventBus(nil) })

	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockFeeds := mock.NewMockFeedRepository(ctrl)
	mockFolders := mock.NewMockFolderRepository(ctrl)
	mockEntries := mock.NewMockEntryRepository(ctrl)

	feedURL := "https://example.com/rss"
	client := &http.Client{Transport: roundTripperFunc(func(req *http.Request) (*http.Response, error) {
		return &http.Response{
			StatusCode: http.StatusOK,
			Body:       io.NopCloser(strings.NewReader(sampleRSS)),
			Header:     make(http.Header),
			Request:    req,
		}, nil
	})}
	mockFeeds.EXPECT().FindByURL(gomock.Any(), feedURL).Return(nil, nil)
	mockFeeds.EXPECT().Create(gomock.Any(), gomock.Any()).DoAndReturn(
		func(_ context.Context, feed model.Feed) (model.Feed, error) {
			feed.ID = 123
			feed.ProxyConfig = &model.ProxyOverrideConfig{Type: "http", Host: "proxy.local", Port: 8080, Username: "SECRET-PROXY-USER", Password: "SECRET-PROXY-PASS"}
			mcpCfg := "SECRET-MCP-CONFIG"
			feed.MCPConfig = &mcpCfg
			errMsg := "SECRET-ERROR-DETAIL"
			feed.ErrorMessage = &errMsg
			feed.SyncFields = map[string]string{"token": "SECRET-SYNC-TOKEN"}
			return feed, nil
		},
	)
	mockEntries.EXPECT().CreateOrUpdateSkippingTombstones(gomock.Any(), gomock.Any()).
		DoAndReturn(func(_ context.Context, entry model.Entry) (bool, error) {
			require.Equal(t, int64(123), entry.FeedID)
			return true, nil
		}).Times(1)

	svc := service.NewFeedService(mockFeeds, mockFolders, mockEntries, nil, nil, network.NewClientFactoryForTest(client), nil, nil)
	_, err := svc.Add(context.Background(), feedURL, nil, "", "article", false)
	require.NoError(t, err)

	evs, raws := pub.take()
	require.GreaterOrEqual(t, len(evs), 2)
	require.Equal(t, plugin.EventFeedCreated, evs[0].Name, "feed.created 必须先于首批 entry.created")
	require.Equal(t, plugin.EventEntryCreated, evs[1].Name)
	all := strings.Join(raws, "\n")
	for _, secret := range []string{"SECRET-PROXY-USER", "SECRET-PROXY-PASS", "SECRET-MCP-CONFIG", "SECRET-ERROR-DETAIL", "SECRET-SYNC-TOKEN"} {
		require.NotContains(t, all, secret)
	}
	require.Contains(t, raws[0], `"ID":123`)
}

func TestFeedService_AddFetchFailureStillEmitsFeedCreated(t *testing.T) {
	pub := &testEventPublisher{active: true}
	service.SetPluginEventBus(pub)
	t.Cleanup(func() { service.SetPluginEventBus(nil) })

	ctrl := gomock.NewController(t)
	defer ctrl.Finish()
	mockFeeds := mock.NewMockFeedRepository(ctrl)
	mockFolders := mock.NewMockFolderRepository(ctrl)
	mockEntries := mock.NewMockEntryRepository(ctrl)

	feedURL := "https://example.com/broken"
	client := &http.Client{Transport: roundTripperFunc(func(req *http.Request) (*http.Response, error) {
		return nil, fmt.Errorf("SECRET-FETCH-ERROR")
	})}
	mockFeeds.EXPECT().FindByURL(gomock.Any(), feedURL).Return(nil, nil)
	mockFeeds.EXPECT().Create(gomock.Any(), gomock.Any()).DoAndReturn(
		func(_ context.Context, feed model.Feed) (model.Feed, error) {
			require.NotNil(t, feed.ErrorMessage)
			feed.ID = 88
			return feed, nil
		},
	)

	svc := service.NewFeedService(mockFeeds, mockFolders, mockEntries, nil, nil, network.NewClientFactoryForTest(client), nil, nil)
	created, err := svc.Add(context.Background(), feedURL, nil, "", "article", false)
	require.NoError(t, err)
	require.Equal(t, int64(88), created.ID)

	evs, raws := pub.take()
	require.Len(t, evs, 1, "首抓失败已入库时也必须发 feed.created（此前漏发）")
	require.Equal(t, plugin.EventFeedCreated, evs[0].Name)
	require.Contains(t, raws[0], `"ID":88`)
	require.NotContains(t, raws[0], "SECRET-FETCH-ERROR")
}
