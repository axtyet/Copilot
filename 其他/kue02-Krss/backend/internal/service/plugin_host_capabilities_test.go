package service

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
)

// ---- 依赖：归一化 / 解析 / 门禁 / 启动排序 ----

func TestNormalizePluginDependencies(t *testing.T) {
	deps, err := NormalizePluginDependencies("demo", []plugin.PluginDependency{
		{ID: " core ", MinVersion: "1.2.0"},
		{ID: "opt", Optional: true},
	})
	require.NoError(t, err)
	require.Equal(t, []plugin.PluginDependency{
		{ID: "core", MinVersion: "1.2.0"},
		{ID: "opt", Optional: true},
	}, deps)

	_, err = NormalizePluginDependencies("demo", []plugin.PluginDependency{{ID: "demo"}})
	require.ErrorContains(t, err, "不能指向自己")

	_, err = NormalizePluginDependencies("demo", []plugin.PluginDependency{{ID: "a"}, {ID: "a"}})
	require.ErrorContains(t, err, "重复")

	_, err = NormalizePluginDependencies("demo", []plugin.PluginDependency{{ID: "bad id!"}})
	require.ErrorContains(t, err, "非法插件 id")

	_, err = NormalizePluginDependencies("demo", []plugin.PluginDependency{{ID: "a", MinVersion: "v1.2"}})
	require.ErrorContains(t, err, "minVersion")

	empty, err := NormalizePluginDependencies("demo", nil)
	require.NoError(t, err)
	require.Nil(t, empty)
}

func depCatalogItem(id, version string, enabled bool, deps ...plugin.PluginDependency) plugin.CatalogItem {
	return plugin.CatalogItem{
		Meta: plugin.Meta{
			ID:           id,
			Name:         "Plugin " + id,
			Version:      version,
			Dependencies: deps,
		},
		Enabled: enabled,
	}
}

func TestResolvePluginDependenciesStatuses(t *testing.T) {
	core := depCatalogItem("core", "1.2.0", true)
	disabled := depCatalogItem("off", "1.0.0", false)
	items := []plugin.CatalogItem{core, disabled}
	demo := depCatalogItem("demo", "1.0.0", false,
		plugin.PluginDependency{ID: "core", MinVersion: "1.2.0"},
		plugin.PluginDependency{ID: "off"},
		plugin.PluginDependency{ID: "missing"},
		plugin.PluginDependency{ID: "old", MinVersion: "2.0.0"},
		plugin.PluginDependency{ID: "opt-missing", Optional: true},
	)
	items = append(items, depCatalogItem("old", "1.0.0", true))

	got := ResolvePluginDependencies(demo.Meta, items)
	require.Len(t, got, 5)
	require.True(t, got[0].Satisfied)
	require.Equal(t, PluginDependencyOK, got[0].Code)
	require.Equal(t, "Plugin core", got[0].Name)

	require.False(t, got[1].Satisfied)
	require.Equal(t, PluginDependencyDisabled, got[1].Code)

	require.False(t, got[2].Satisfied)
	require.Equal(t, PluginDependencyMissing, got[2].Code)

	require.False(t, got[3].Satisfied)
	require.Equal(t, PluginDependencyVersion, got[3].Code)

	// 可选依赖：永不阻塞（Satisfied=true），但保留真实原因供 UI 说明。
	require.True(t, got[4].Satisfied)
	require.Equal(t, PluginDependencyMissing, got[4].Code)

	require.Nil(t, ResolvePluginDependencies(core.Meta, items))
}

func TestCheckPluginEnableDependencies(t *testing.T) {
	core := depCatalogItem("core", "1.2.0", true)
	off := depCatalogItem("off", "1.0.0", false)
	demo := depCatalogItem("demo", "1.0.0", false,
		plugin.PluginDependency{ID: "core", MinVersion: "1.2.0"},
	)
	items := []plugin.CatalogItem{core, off, demo}
	require.NoError(t, CheckPluginEnableDependencies(demo, items))

	// 依赖未启用
	offDemo := depCatalogItem("demo", "1.0.0", false, plugin.PluginDependency{ID: "off"})
	err := CheckPluginEnableDependencies(offDemo, items)
	require.ErrorIs(t, err, ErrPluginDependencyUnsatisfied)
	require.Contains(t, err.Error(), "未启用")

	// 依赖未安装
	missingDemo := depCatalogItem("demo", "1.0.0", false, plugin.PluginDependency{ID: "ghost"})
	err = CheckPluginEnableDependencies(missingDemo, items)
	require.ErrorIs(t, err, ErrPluginDependencyUnsatisfied)
	require.Contains(t, err.Error(), "未安装")

	// 依赖版本过低
	lowDemo := depCatalogItem("demo", "1.0.0", false, plugin.PluginDependency{ID: "core", MinVersion: "2.0.0"})
	err = CheckPluginEnableDependencies(lowDemo, items)
	require.ErrorIs(t, err, ErrPluginDependencyUnsatisfied)
	require.Contains(t, err.Error(), "版本过低")

	// 可选依赖缺失放行
	optDemo := depCatalogItem("demo", "1.0.0", false, plugin.PluginDependency{ID: "ghost", Optional: true})
	require.NoError(t, CheckPluginEnableDependencies(optDemo, items[:2]))

	// 成环（两项都已启用且互为主要依赖）
	a := depCatalogItem("a", "1.0.0", true, plugin.PluginDependency{ID: "b"})
	b := depCatalogItem("b", "1.0.0", true, plugin.PluginDependency{ID: "a"})
	err = CheckPluginEnableDependencies(a, []plugin.CatalogItem{a, b})
	require.ErrorIs(t, err, ErrPluginDependencyCycle)
	require.Contains(t, err.Error(), "a → b → a")
}

func TestCheckPluginDependents(t *testing.T) {
	core := depCatalogItem("core", "1.0.0", true)
	dep := depCatalogItem("plugin-a", "1.0.0", true, plugin.PluginDependency{ID: "core"})
	opt := depCatalogItem("plugin-b", "1.0.0", true, plugin.PluginDependency{ID: "core", Optional: true})
	items := []plugin.CatalogItem{core, dep, opt}

	err := CheckPluginDependents("core", items)
	require.ErrorIs(t, err, ErrPluginRequiredByDependents)
	require.Contains(t, err.Error(), "Plugin plugin-a")
	require.NotContains(t, err.Error(), "plugin-b")

	// 依赖方停用后不再阻塞
	dep.Enabled = false
	items[1] = dep
	require.NoError(t, CheckPluginDependents("core", items))
	require.NoError(t, CheckPluginDependents("plugin-a", items))
}

func TestOrderManifestIDsByDependencies(t *testing.T) {
	manifests := map[string]pluginManifest{
		"base":  {ID: "base"},
		"mid":   {ID: "mid", Dependencies: []plugin.PluginDependency{{ID: "base"}}},
		"top":   {ID: "top", Dependencies: []plugin.PluginDependency{{ID: "mid"}, {ID: "base"}}},
		"other": {ID: "other"},
		"opt":   {ID: "opt", Dependencies: []plugin.PluginDependency{{ID: "top", Optional: true}}},
	}
	enabled := map[string]bool{"base": true, "mid": true, "top": true, "other": true, "opt": true}
	order := orderManifestIDsByDependencies(manifests, enabled)
	pos := make(map[string]int, len(order))
	for i, id := range order {
		pos[id] = i
	}
	require.Len(t, order, 5)
	require.Less(t, pos["base"], pos["mid"])
	require.Less(t, pos["mid"], pos["top"])
	require.Less(t, pos["base"], pos["top"])

	// 只把启用集合纳入排序
	order = orderManifestIDsByDependencies(manifests, map[string]bool{"other": true})
	require.Equal(t, []string{"other"}, order)

	// 成环：不丢项，剩余按 id 兜底
	cyclic := map[string]pluginManifest{
		"a": {ID: "a", Dependencies: []plugin.PluginDependency{{ID: "b"}}},
		"b": {ID: "b", Dependencies: []plugin.PluginDependency{{ID: "a"}}},
		"c": {ID: "c"},
	}
	order = orderManifestIDsByDependencies(cyclic, map[string]bool{"a": true, "b": true, "c": true})
	require.Len(t, order, 3)
	require.Equal(t, "c", order[0])
}

// ---- 生命周期钩子派发 ----

type lifecycleTestPlugin struct {
	meta   plugin.Meta
	mu     sync.Mutex
	events []plugin.LifecycleEvent
	err    error
}

func (p *lifecycleTestPlugin) Meta() plugin.Meta                          { return p.meta }
func (p *lifecycleTestPlugin) Actions() []plugin.Action                   { return nil }
func (p *lifecycleTestPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p *lifecycleTestPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p *lifecycleTestPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }
func (p *lifecycleTestPlugin) HandleLifecycle(_ context.Context, ev plugin.LifecycleEvent) error {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.events = append(p.events, ev)
	return p.err
}
func (p *lifecycleTestPlugin) recorded() []plugin.LifecycleEvent {
	p.mu.Lock()
	defer p.mu.Unlock()
	return append([]plugin.LifecycleEvent(nil), p.events...)
}

func TestLifecycleDispatchInstallUpgradeEnable(t *testing.T) {
	reg := plugin.NewRegistry()
	impl := &lifecycleTestPlugin{meta: plugin.Meta{ID: "demo", Version: "1.0.0"}}
	require.NoError(t, reg.Register(impl))
	settings := newMemSettings()
	svc := &pluginService{registry: reg, settings: settings}
	ctx := context.Background()

	// 首次启用 → install，并记录版本
	svc.dispatchLifecycleOnEnable(ctx, "demo")
	evs := impl.recorded()
	require.Len(t, evs, 1)
	require.Equal(t, plugin.LifecycleEventInstall, evs[0].Event)
	require.Equal(t, "demo", evs[0].PluginID)
	require.Equal(t, "1.0.0", evs[0].ToVersion)
	require.Equal(t, "1.0.0", svc.lifecycleVersion(ctx, "demo"))
	// 内部键在独立命名空间，不污染 plugin.<id>.* 设置前缀
	require.Contains(t, settings.data, "plugin-lifecycle.demo")
	require.NotContains(t, settings.data, "plugin.demo.plugin-lifecycle")

	// 同版本再次启用 → enable（无 FromVersion）
	svc.dispatchLifecycleOnEnable(ctx, "demo")
	evs = impl.recorded()
	require.Len(t, evs, 2)
	require.Equal(t, plugin.LifecycleEventEnable, evs[1].Event)

	// 版本变化 → upgrade{FromVersion, ToVersion} 并更新记录
	impl.meta.Version = "1.1.0"
	svc.dispatchLifecycleOnEnable(ctx, "demo")
	evs = impl.recorded()
	require.Len(t, evs, 3)
	require.Equal(t, plugin.LifecycleEventUpgrade, evs[2].Event)
	require.Equal(t, "1.0.0", evs[2].FromVersion)
	require.Equal(t, "1.1.0", evs[2].ToVersion)
	require.Equal(t, "1.1.0", svc.lifecycleVersion(ctx, "demo"))

	// 钩子报错：记账已完成、不重试、不影响后续 enable 判定
	impl.err = context.DeadlineExceeded
	svc.dispatchLifecycle(ctx, "demo", plugin.LifecycleEvent{Event: plugin.LifecycleEventDisable, ToVersion: "1.1.0"}, time.Second)
	require.Len(t, impl.recorded(), 4)

	// 没有实现 LifecycleHandler 的插件：静默 no-op
	reg2 := plugin.NewRegistry()
	require.NoError(t, reg2.Register(newShellPlugin(pluginManifest{ID: "plain", Version: "1.0.0"})))
	svc2 := &pluginService{registry: reg2, settings: newMemSettings()}
	svc2.dispatchLifecycleOnEnable(ctx, "plain")
	require.Equal(t, "1.0.0", svc2.lifecycleVersion(ctx, "plain"))
}

// ---- 持久数据目录 / 子进程环境 ----

func TestPluginHostDataDir(t *testing.T) {
	dataDir := t.TempDir()
	h := NewPluginHost(plugin.NewRegistry(), nil, filepath.Join(dataDir, "plugins"), WithPluginDataDir(dataDir))
	require.Equal(t, filepath.Join(dataDir, "plugin-data", "demo.ext"), h.DataDir("demo.ext"))
	require.Equal(t, "", h.DataDir(""))
	require.Equal(t, "", h.DataDir("../escape"))

	// 未显式配 dataDir：落在插件目录的父目录下（与沙箱 deny 的 dataDir 同一口径）
	h2 := NewPluginHost(plugin.NewRegistry(), nil, filepath.Join(dataDir, "plugins"))
	require.Equal(t, filepath.Join(dataDir, "plugin-data", "demo"), h2.DataDir("demo"))
}

func TestPluginChildEnvDataDir(t *testing.T) {
	pluginDir := t.TempDir()
	envNoDir := pluginChildEnv(pluginDir, "/tmp/s.sock", "tok", "demo", "http://127.0.0.1:1", false, "")
	for _, kv := range envNoDir {
		require.False(t, strings.HasPrefix(kv, "KRSS_PLUGIN_DATA_DIR="), "空数据目录不应注入变量")
	}
	dataDir := filepath.Join(t.TempDir(), "plugin-data", "demo")
	env := pluginChildEnv(pluginDir, "/tmp/s.sock", "tok", "demo", "http://127.0.0.1:1", false, dataDir)
	require.Contains(t, env, "KRSS_PLUGIN_DATA_DIR="+dataDir)
}

// ---- 宿主事件发射（新事件目录） ----

type captureEventPublisher struct {
	mu      sync.Mutex
	events  []plugin.Event
	payload []string
	active  bool
}

func (p *captureEventPublisher) Publish(name string, payload any) {
	p.mu.Lock()
	defer p.mu.Unlock()
	raw, _ := json.Marshal(payload)
	p.events = append(p.events, plugin.Event{Name: name, Payload: raw})
	p.payload = append(p.payload, string(raw))
}
func (p *captureEventPublisher) Active() bool { return p.active }
func (p *captureEventPublisher) take() []plugin.Event {
	p.mu.Lock()
	defer p.mu.Unlock()
	out := append([]plugin.Event(nil), p.events...)
	p.events = nil
	p.payload = nil
	return out
}

func (p *captureEventPublisher) takeRaw() []string {
	p.mu.Lock()
	defer p.mu.Unlock()
	out := append([]string(nil), p.payload...)
	p.events = nil
	p.payload = nil
	return out
}

func TestPluginEventCatalogIncludesLifecycleEvents(t *testing.T) {
	for _, ev := range []string{
		plugin.EventEntryUpdated, plugin.EventEntryRead, plugin.EventEntryUnread,
		plugin.EventEntryStarred, plugin.EventEntryUnstarred,
		plugin.EventFeedCreated, plugin.EventFeedUpdated, plugin.EventFeedDeleted,
		plugin.EventFolderCreated, plugin.EventFolderUpdated, plugin.EventFolderDeleted,
		plugin.EventFilterCreated, plugin.EventFilterUpdated, plugin.EventFilterDeleted,
	} {
		require.True(t, plugin.ValidEvent(ev), "事件应收录在 AllEvents: %s", ev)
	}
}

func TestEmitPluginEventsHelpers(t *testing.T) {
	pub := &captureEventPublisher{active: true}
	SetPluginEventBus(pub)
	t.Cleanup(func() { SetPluginEventBus(nil) })

	publishFeedEvent(plugin.EventFeedCreated, model.Feed{ID: 7, Title: "demo"})
	publishFolderEvent(plugin.EventFolderUpdated, model.Folder{ID: 3, Name: "folder"})
	publishFilterEvent(plugin.EventFilterDeleted, model.Filter{ID: 9, Name: "rule"})
	publishEntryStateEvent(true, plugin.EventEntryRead, plugin.EventEntryUnread, []int64{1, 2}, 0, 0, false)
	publishEntryStateEvent(false, plugin.EventEntryRead, plugin.EventEntryUnread, []int64{5}, 7, 0, false)
	publishEntryStateEvent(true, plugin.EventEntryRead, plugin.EventEntryUnread, nil, 0, 4, true)
	publishEntryStateEvent(true, plugin.EventEntryStarred, plugin.EventEntryUnstarred, []int64{8}, 0, 0, false)

	events := pub.take()
	require.Len(t, events, 7)
	require.Equal(t, []string{
		plugin.EventFeedCreated, plugin.EventFolderUpdated, plugin.EventFilterDeleted,
		plugin.EventEntryRead, plugin.EventEntryUnread, plugin.EventEntryRead, plugin.EventEntryStarred,
	}, []string{events[0].Name, events[1].Name, events[2].Name, events[3].Name, events[4].Name, events[5].Name, events[6].Name})

	// 总线未装配（Active=false）时不发射
	pub.active = false
	publishFeedEvent(plugin.EventFeedDeleted, model.Feed{ID: 1})
	require.Empty(t, pub.take())
}

// TestPluginEventPayloadsStripCredentials 事件载荷不得带出订阅代理口令、MCP 配置、同步字段、
// 抓取错误详情与规则 webhook/插件动作私有配置（文档承诺「载荷只含公开安全字段」）。
func TestPluginEventPayloadsStripCredentials(t *testing.T) {
	pub := &captureEventPublisher{active: true}
	SetPluginEventBus(pub)
	t.Cleanup(func() { SetPluginEventBus(nil) })

	feed := model.Feed{
		ID:    7,
		Title: "demo",
		ProxyMode: func() *model.ProxyMode {
			m := model.ProxyModeProxy
			return &m
		}(),
		ProxyConfig:  &model.ProxyOverrideConfig{Type: "http", Host: "proxy.local", Port: 8080, Username: "SECRET-PROXY-USER", Password: "SECRET-PROXY-PASS"},
		MCPConfig:    capStrPtr("SECRET-MCP-CONFIG"),
		SyncFields:   map[string]string{"token": "SECRET-SYNC-TOKEN"},
		ErrorMessage: capStrPtr("SECRET-ERROR-URL"),
	}
	folder := model.Folder{
		ID:          3,
		Name:        "folder",
		ProxyConfig: &model.ProxyOverrideConfig{Type: "http", Host: "fproxy.local", Port: 8081, Username: "SECRET-FOLDER-USER", Password: "SECRET-FOLDER-PASS"},
	}
	filter := model.Filter{
		ID:        9,
		Name:      "rule",
		LastError: capStrPtr("SECRET-LAST-ERROR"),
		Actions: model.FilterActions{
			Webhook:    true,
			WebhookURL: "https://hook.example/SECRET-WEBHOOK",
			PluginActions: []model.PluginActionRef{
				{Plugin: "bark", Action: "push", Config: map[string]string{"device_key": "SECRET-ACTION-KEY"}},
			},
		},
	}
	publishFeedEvent(plugin.EventFeedUpdated, feed)
	publishFolderEvent(plugin.EventFolderUpdated, folder)
	publishFilterEvent(plugin.EventFilterUpdated, filter)
	publishEntryStateEvent(true, plugin.EventEntryRead, plugin.EventEntryUnread, []int64{1, 2, 1, 3}, 7, 0, false)

	raw := pub.takeRaw()
	require.Len(t, raw, 4)
	all := strings.Join(raw, "\n")
	for _, secret := range []string{
		"SECRET-PROXY-USER", "SECRET-PROXY-PASS", "SECRET-MCP-CONFIG", "SECRET-SYNC-TOKEN", "SECRET-ERROR-URL",
		"SECRET-FOLDER-USER", "SECRET-FOLDER-PASS", "SECRET-LAST-ERROR", "SECRET-WEBHOOK", "SECRET-ACTION-KEY",
	} {
		require.NotContains(t, all, secret)
	}
	// 非敏感结构仍保留：代理 host / 端口，规则动作的插件名 + 动作名。
	require.Contains(t, raw[0], "proxy.local")
	require.Contains(t, raw[0], "8080")
	require.Contains(t, raw[1], "fproxy.local")
	require.Contains(t, raw[2], `"plugin":"bark"`)
	require.Contains(t, raw[2], `"action":"push"`)
	// 条目 id 去重（保持首次出现顺序）。
	require.Contains(t, raw[3], `"entryIds":[1,2,3]`)

	// 深拷贝：脱敏不应改写调用方持有的原始结构（凭证仍在，供宿主自身使用）。
	require.Equal(t, "SECRET-PROXY-PASS", feed.ProxyConfig.Password)
	require.Equal(t, "SECRET-FOLDER-PASS", folder.ProxyConfig.Password)
	require.Equal(t, "https://hook.example/SECRET-WEBHOOK", filter.Actions.WebhookURL)
	require.Equal(t, "SECRET-ACTION-KEY", filter.Actions.PluginActions[0].Config["device_key"])
}

func capStrPtr(s string) *string { return &s }

// ---- 诊断日志尾部 ----

func TestReadPluginLogTail(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "plugin.log")
	require.NoError(t, os.WriteFile(path, []byte("hello world"), 0o600))
	tail, truncated := readPluginLogTail(path, 32*1024)
	require.Equal(t, "hello world", tail)
	require.False(t, truncated)

	tail, truncated = readPluginLogTail(path, 5)
	require.Equal(t, "world", tail)
	require.True(t, truncated)

	tail, truncated = readPluginLogTail(filepath.Join(dir, "missing.log"), 32)
	require.Equal(t, "", tail)
	require.False(t, truncated)
}

func TestMissingStrings(t *testing.T) {
	require.Equal(t, []string{"b", "c"}, missingStrings([]string{"a", "b", "b", "c"}, []string{"a"}))
	require.Empty(t, missingStrings(nil, []string{"a"}))
}

// memSettings 本文件用的最小设置仓储实现（package service 内测用；package service_test 的同名桩不可见）。
type memSettings struct {
	data map[string]model.Setting
}

func newMemSettings() *memSettings { return &memSettings{data: make(map[string]model.Setting)} }

func (s *memSettings) Get(_ context.Context, key string) (*model.Setting, error) {
	if v, ok := s.data[key]; ok {
		vv := v
		return &vv, nil
	}
	return nil, nil
}
func (s *memSettings) Set(_ context.Context, key, value string) error {
	s.data[key] = model.Setting{Key: key, Value: value, UpdatedAt: time.Now().UTC()}
	return nil
}
func (s *memSettings) SetMany(_ context.Context, values map[string]string) error {
	for k, v := range values {
		s.data[k] = model.Setting{Key: k, Value: v, UpdatedAt: time.Now().UTC()}
	}
	return nil
}
func (s *memSettings) GetByPrefix(_ context.Context, prefix string) ([]model.Setting, error) {
	out := make([]model.Setting, 0)
	for k, v := range s.data {
		if strings.HasPrefix(k, prefix) {
			out = append(out, v)
		}
	}
	return out, nil
}
func (s *memSettings) Delete(_ context.Context, key string) error {
	delete(s.data, key)
	return nil
}
func (s *memSettings) DeleteByPrefix(_ context.Context, prefix string) (int64, error) {
	var n int64
	for k := range s.data {
		if strings.HasPrefix(k, prefix) {
			delete(s.data, k)
			n++
		}
	}
	return n, nil
}
