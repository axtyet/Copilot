package service_test

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

type bundlePersistentManager interface {
	ImportBundle(ctx context.Context, rawURL string) (service.MarketItem, error)
	RemoveImportedBundle(ctx context.Context, rawURL string) error
	AddInstalledBundle(ctx context.Context, id string) (service.MarketItem, error)
	RemoveInstalledBundle(ctx context.Context, id string, uninstallMembers bool) (service.BundleRemoveResult, error)
}

func findBundleMarketItem(items []service.MarketItem, id string) *service.MarketItem {
	for i := range items {
		if items[i].ID == id {
			return &items[i]
		}
	}
	return nil
}

type bundleMarketPluginDef struct {
	id      string
	name    string
	version string
	pkg     []byte
}

// bundleMarketFixture 可变的假市场源：测试中途可加插件 / 包，模拟市场更新与失败重试。
type bundleMarketFixture struct {
	mu      sync.Mutex
	plugins map[string]bundleMarketPluginDef
	bundles []map[string]any
	server  *httptest.Server
}

func newBundleMarketFixture(t *testing.T) *bundleMarketFixture {
	t.Helper()
	f := &bundleMarketFixture{plugins: map[string]bundleMarketPluginDef{}}
	f.server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasPrefix(r.URL.Path, "/pkg/") {
			key := strings.TrimSuffix(strings.TrimPrefix(r.URL.Path, "/pkg/"), ".zip")
			f.mu.Lock()
			def, ok := f.plugins[key]
			f.mu.Unlock()
			if !ok {
				http.NotFound(w, r)
				return
			}
			_, _ = w.Write(def.pkg)
			return
		}
		if r.URL.Path != "/registry.json" {
			http.NotFound(w, r)
			return
		}
		f.mu.Lock()
		entries := make([]map[string]any, 0, len(f.plugins))
		for key, def := range f.plugins {
			sum := sha256.Sum256(def.pkg)
			entries = append(entries, map[string]any{
				"id": def.id, "name": def.name, "description": def.name + " 描述", "version": def.version,
				"tier": "official",
				"platforms": map[string]any{
					platformKey(): map[string]any{
						"url":    f.server.URL + "/pkg/" + key + ".zip",
						"size":   len(def.pkg),
						"sha256": hex.EncodeToString(sum[:]),
					},
				},
			})
		}
		bundles := append([]map[string]any(nil), f.bundles...)
		f.mu.Unlock()
		body, err := json.Marshal(map[string]any{"version": 1, "plugins": entries, "bundles": bundles})
		require.NoError(t, err)
		_, _ = w.Write(body)
	}))
	t.Cleanup(f.server.Close)
	return f
}

var bundlePluginPkgCache sync.Map

func bundlePluginPackage(t *testing.T, id, version string, permissions, hosts []string) []byte {
	t.Helper()
	key := fmt.Sprintf("%s\x00%s\x00%s\x00%s", id, version, strings.Join(permissions, "\x01"), strings.Join(hosts, "\x01"))
	if cached, ok := bundlePluginPkgCache.Load(key); ok {
		return cached.([]byte)
	}
	bin, err := os.ReadFile(pluginsrvBinary(t))
	require.NoError(t, err)
	pkg := pluginZipWithManifest(t, id, version, bin, permissions, hosts)
	bundlePluginPkgCache.Store(key, pkg)
	return pkg
}

func (f *bundleMarketFixture) addPlugin(t *testing.T, id, version string, permissions, hosts []string) {
	t.Helper()
	pkg := bundlePluginPackage(t, id, version, permissions, hosts)
	f.mu.Lock()
	f.plugins[id] = bundleMarketPluginDef{id: id, name: id + " 插件", version: version, pkg: pkg}
	f.mu.Unlock()
}

func (f *bundleMarketFixture) setBundles(bundles []map[string]any) {
	f.mu.Lock()
	f.bundles = bundles
	f.mu.Unlock()
}

type persistentBundleEnv struct {
	svc       service.PluginService
	mkt       marketInstaller
	reg       *plugin.Registry
	settings  *settingsStub
	grantRepo repository.PluginGrantRepository
	market    *bundleMarketFixture
	db        *sql.DB
	host      *service.PluginHost
	topicURL  string
	rawBase   string
}

func newPersistentBundleEnv(t *testing.T, market *bundleMarketFixture, configure func(*plugin.Registry)) *persistentBundleEnv {
	t.Helper()
	db := testutil.NewTestDB(t)
	pluginRepo := repository.NewPluginRepository(db)
	grantRepo := repository.NewPluginGrantRepository(db)
	settingsRepo := newSettingsStub()
	reg := plugin.NewRegistry()
	if configure != nil {
		configure(reg)
	}
	pluginsDir := shortTempDir(t)
	host := service.NewPluginHost(reg, pluginRepo, pluginsDir,
		service.WithPluginReadyTimeout(2*time.Second),
		service.WithPluginBackoff(10*time.Millisecond, 50*time.Millisecond),
		service.WithPluginStopGrace(50*time.Millisecond),
	)
	t.Cleanup(host.Stop)
	env := &persistentBundleEnv{reg: reg, settings: settingsRepo, grantRepo: grantRepo, market: market, db: db, host: host}
	env.rebuildService(t)
	return env
}

func (e *persistentBundleEnv) rebuildService(t *testing.T) {
	t.Helper()
	pluginRepo := repository.NewPluginRepository(e.db)
	opts := []service.PluginServiceOption{
		service.WithPluginHost(e.host),
		service.WithPluginMarket(e.market.server.URL+"/registry.json", e.market.server.Client()),
		service.WithPluginTopic("off"),
		service.WithPluginDataRepo(repository.NewPluginDataRepository(e.db)),
		service.WithPluginGrantRepo(e.grantRepo),
	}
	if e.topicURL != "" {
		opts = append(opts, service.WithPluginTopic(e.topicURL))
	}
	if e.rawBase != "" {
		opts = append(opts, service.WithPluginBundleRawBase(e.rawBase))
	}
	e.svc = service.NewPluginService(e.reg, pluginRepo, e.settings, opts...)
	e.mkt = asMarket(t, e.svc)
}

func (e *persistentBundleEnv) manager(t *testing.T) bundlePersistentManager {
	t.Helper()
	m, ok := e.svc.(bundlePersistentManager)
	require.True(t, ok, "插件服务应实现持久化插件包管理方法")
	return m
}

func TestRemoveInstalledBundle_UninstallsMergedMembersBeyondSnapshot(t *testing.T) {
	fx := newBundleMarketFixture(t)
	fx.addPlugin(t, "bark", "1.0.0", nil, nil)
	fx.addPlugin(t, "bilicomments", "1.0.0", nil, nil)
	regURL := fx.server.URL
	fx.setBundles([]map[string]any{{
		"id": "combo", "name": "组合",
		"plugins": []any{
			map[string]any{"url": regURL + "#bark"},
			map[string]any{"url": regURL + "#bilicomments"},
		},
	}})
	env := newPersistentBundleEnv(t, fx, nil)
	ctx := context.Background()
	_, err := env.mkt.InstallFromMarket(ctx, "bark", "")
	require.NoError(t, err)
	_, err = env.mkt.InstallFromMarket(ctx, "bilicomments", "")
	require.NoError(t, err)
	// 本地快照只有 bark；市场合并成员里有 bilicomments（单独安装过），同时卸载应把两者都卸掉。
	require.NoError(t, env.settings.Set(ctx, "market.installed_bundles",
		`[{"id":"combo","name":"组合","tier":"official","members":[{"url":"`+regURL+`#bark"}]}]`))

	res, err := env.manager(t).RemoveInstalledBundle(ctx, "combo", true)
	require.NoError(t, err)
	require.Empty(t, res.Failed)
	require.Empty(t, res.Plugins, "合并成员里已装的外部插件都应被卸载")
}

func TestAddAndRemoveInstalledBundle(t *testing.T) {
	fx := newBundleMarketFixture(t)
	fx.addPlugin(t, "foo", "1.0.0", nil, nil)
	fx.addPlugin(t, "bar", "1.0.0", nil, nil)
	regURL := fx.server.URL
	fx.setBundles([]map[string]any{{
		"id": "starter", "name": "测试组合", "description": "组合包",
		"plugins": []map[string]any{{"url": regURL + "#foo"}, {"url": regURL + "#bar"}},
	}})
	env := newPersistentBundleEnv(t, fx, nil)
	ctx := context.Background()
	m := env.manager(t)

	// 单独装了 foo，还未加入包记录：按钮应可「添加到已安装」。
	_, err := env.mkt.InstallFromMarket(ctx, "foo", "1.0.0")
	require.NoError(t, err)
	items, err := env.mkt.Market(ctx)
	require.NoError(t, err)
	bundle := findBundleMarketItem(items, "starter")
	require.NotNil(t, bundle)
	require.Equal(t, "bundle", bundle.Kind)
	require.False(t, bundle.BundleInstalled)

	added, err := m.AddInstalledBundle(ctx, "starter")
	require.NoError(t, err)
	require.True(t, added.BundleInstalled)
	items, err = env.mkt.Market(ctx)
	require.NoError(t, err)
	bundle = findBundleMarketItem(items, "starter")
	require.True(t, bundle.BundleInstalled)
	require.Len(t, bundle.Plugins, 2)
	catalog, err := env.svc.Catalog(ctx)
	require.NoError(t, err)
	require.Len(t, catalog, 1, "添加到已安装不应安装成员插件")

	// 仅移除插件包：记录消失，已装插件保留。
	res, err := m.RemoveInstalledBundle(ctx, "starter", false)
	require.NoError(t, err)
	require.Len(t, res.Plugins, 1)
	require.Empty(t, res.Failed)
	items, err = env.mkt.Market(ctx)
	require.NoError(t, err)
	bundle = findBundleMarketItem(items, "starter")
	require.NotNil(t, bundle)
	require.False(t, bundle.BundleInstalled)

	// 再次加入并同时卸载成员：foo 被卸，bar 未装跳过。
	_, err = m.AddInstalledBundle(ctx, "starter")
	require.NoError(t, err)
	res, err = m.RemoveInstalledBundle(ctx, "starter", true)
	require.NoError(t, err)
	require.Empty(t, res.Failed)
	require.Empty(t, res.Plugins)
	_, err = m.RemoveInstalledBundle(ctx, "starter", false)
	require.ErrorIs(t, err, service.ErrPluginBundleRecordNotFound)

	_, err = m.AddInstalledBundle(ctx, "no-such-bundle")
	require.ErrorIs(t, err, service.ErrPluginBundleNotFound)
}

func TestRemoveInstalledBundle_SkipsBuiltinMembers(t *testing.T) {
	fx := newBundleMarketFixture(t)
	fx.addPlugin(t, "foo", "1.0.0", nil, nil)
	regURL := fx.server.URL
	fx.setBundles([]map[string]any{{
		"id": "with-builtin", "name": "含内置成员", "plugins": []map[string]any{{"url": regURL + "#foo"}},
	}})
	env := newPersistentBundleEnv(t, fx, func(reg *plugin.Registry) {
		require.NoError(t, reg.Register(fakePluginWithAction{
			meta:   plugin.Meta{ID: "core", Name: "内置核心", Builtin: true},
			action: fakeAction{id: "log"},
		}))
	})
	ctx := context.Background()
	m := env.manager(t)
	_, err := env.mkt.InstallFromMarket(ctx, "foo", "1.0.0")
	require.NoError(t, err)
	// 直接种一条含「不可卸载内置插件 + 可卸载外部成员」的记录：内置成员不计入可卸载数，
	// 也不应作为失败项返回；外部成员照常卸载。
	seed := []map[string]any{{
		"id": "with-builtin", "name": "含内置成员", "tier": "official",
		"members":     []map[string]any{{"url": regURL + "#core"}, {"url": regURL + "#foo"}},
		"installedAt": "2026-01-01T00:00:00Z",
	}}
	raw, err := json.Marshal(seed)
	require.NoError(t, err)
	require.NoError(t, env.settings.Set(ctx, "market.installed_bundles", string(raw)))

	res, err := m.RemoveInstalledBundle(ctx, "with-builtin", true)
	require.NoError(t, err)
	require.Empty(t, res.Failed, "内置成员不应计入可卸载成员失败项")
	var hasCore, hasFoo bool
	for _, it := range res.Plugins {
		if it.ID == "core" {
			hasCore = true
		}
		if it.ID == "foo" {
			hasFoo = true
		}
	}
	require.True(t, hasCore)
	require.False(t, hasFoo, "外部成员应照常卸载")
}

func TestImportedBundleRecordSurvivesSourceRemovalAndFailure(t *testing.T) {
	fx := newBundleMarketFixture(t)
	fx.addPlugin(t, "bark", "1.0.0", nil, nil)
	fx.addPlugin(t, "bilicomments", "1.0.0", nil, nil)
	regURL := fx.server.URL
	var fail bool
	bundleSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if fail {
			http.NotFound(w, r)
			return
		}
		_, _ = w.Write([]byte(`{"schemaVersion":1,"id":"combo","name":"导入组合","description":"说明","plugins":[{"url":"`+regURL+`#bark"},{"url":"`+regURL+`#bilicomments"}]}`))
	}))
	defer bundleSrv.Close()
	bundleURL := bundleSrv.URL + "/bundle.json"

	env := newPersistentBundleEnv(t, fx, nil)
	ctx := context.Background()
	m := env.manager(t)
	item, err := m.ImportBundle(ctx, bundleURL)
	require.NoError(t, err)
	require.True(t, strings.HasPrefix(item.ID, "imported:"), item.ID)
	require.True(t, strings.HasSuffix(item.ID, ":combo"), item.ID)
	itemID := item.ID
	require.True(t, item.SourceRemovable)

	_, err = m.AddInstalledBundle(ctx, item.ID)
	require.NoError(t, err)

	// 来源拉取失败但本地有安装记录：发现/已安装页仍以本地快照展示（可管理，且来源链接还可移除）。
	fail = true
	env.rebuildService(t) // 模拟重启：同一 DB / 设置 / 宿主重建服务，清掉导入解析的内存缓存。
	items, err := env.mkt.Market(ctx)
	require.NoError(t, err)
	got := findBundleMarketItem(items, itemID)
	require.NotNil(t, got)
	require.True(t, got.BundleInstalled)
	require.Equal(t, "local", got.Tier)
	require.Empty(t, got.Error, "有安装记录时来源失败不应变成加载失败占位")
	require.True(t, got.SourceRemovable, "导入链接还在时应仍可移除来源")
	require.Len(t, got.Plugins, 2)

	// 移除来源：来源链接消失，记录与本地快照保留，但不再显示移除来源。
	require.NoError(t, env.manager(t).RemoveImportedBundle(ctx, bundleURL))
	items, err = env.mkt.Market(ctx)
	require.NoError(t, err)
	got = findBundleMarketItem(items, itemID)
	require.NotNil(t, got, "移除来源后已安装记录仍应保留在列表里")
	require.True(t, got.BundleInstalled)
	require.Equal(t, "local", got.Tier)
	require.Empty(t, got.Source)
	require.False(t, got.SourceRemovable)
}

func TestMarket_DegradesToLocalBundlesWhenRegistryUnavailable(t *testing.T) {
	fx := newBundleMarketFixture(t)
	fx.addPlugin(t, "bark", "1.0.0", nil, nil)
	env := newPersistentBundleEnv(t, fx, nil)
	ctx := context.Background()
	require.NoError(t, env.settings.Set(ctx, "market.installed_bundles", `[{"id":"imported:old","name":"旧组合","tier":"official","source":"https://example.com/old.json","members":[{"url":"https://example.com/registry.json#bark"}]}]`))

	fx.server.Close()
	items, err := env.mkt.Market(ctx)
	require.NoError(t, err)
	got := findBundleMarketItem(items, "imported:old")
	require.NotNil(t, got)
	require.Equal(t, "local", got.Tier)
	require.True(t, got.BundleInstalled)
	require.Len(t, got.Plugins, 1)

	// 没有任何本地记录的新实例：市场不可用仍应报错，保持原有错误语义。
	fx2 := newBundleMarketFixture(t)
	fx2.server.Close()
	env2 := newPersistentBundleEnv(t, fx2, nil)
	_, err = env2.mkt.Market(ctx)
	require.Error(t, err)
}

func TestSearchMarket_CommunityBundleInstallRecordAndSnapshotUpgrade(t *testing.T) {
	fx := newBundleMarketFixture(t)
	fx.addPlugin(t, "bark", "1.0.0", nil, nil)
	fx.addPlugin(t, "rsshub", "1.0.0", nil, nil)
	regURL := fx.server.URL
	var rawMu sync.Mutex
	rawBody := `{"id":"starter","name":"社区组合","description":"社区发现的组合","author":"alice","plugins":[{"url":"`+regURL+`#bark"}]}`
	rawSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/community-raw/alice/demo/main/bundle.json" {
			rawMu.Lock()
			body := rawBody
			rawMu.Unlock()
			_, _ = w.Write([]byte(body))
			return
		}
		http.NotFound(w, r)
	}))
	defer rawSrv.Close()
	topic := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"items":[{"full_name":"alice/demo","name":"demo","description":"repo","html_url":"https://github.com/alice/demo","default_branch":"main"}]}`))
	}))
	defer topic.Close()

	env := newPersistentBundleEnv(t, fx, nil)
	env.topicURL = topic.URL + "/topics/krss-plugin"
	env.rawBase = rawSrv.URL + "/community-raw"
	env.rebuildService(t)
	ctx := context.Background()
	m := env.manager(t)

	results, err := env.mkt.SearchMarket(ctx, "社区组合")
	require.NoError(t, err)
	bundle := findBundleMarketItem(results, "alice/demo")
	require.NotNil(t, bundle)
	require.Equal(t, "bundle", bundle.Kind)
	require.Equal(t, "community", bundle.Tier)
	require.False(t, bundle.BundleInstalled)

	_, err = m.AddInstalledBundle(ctx, "alice/demo")
	require.NoError(t, err)
	results, err = env.mkt.SearchMarket(ctx, "社区组合")
	require.NoError(t, err)
	bundle = findBundleMarketItem(results, "alice/demo")
	require.NotNil(t, bundle)
	require.True(t, bundle.BundleInstalled, "安装社区包后搜索应带出已安装标记")
	require.Equal(t, "community", bundle.Tier)

	// 常规市场清单里也能看到已装社区包；社区源可达时带来源徽标，来源失败时回退本地快照。
	items, err := env.mkt.Market(ctx)
	require.NoError(t, err)
	fallback := findBundleMarketItem(items, "alice/demo")
	require.NotNil(t, fallback)
	require.True(t, fallback.BundleInstalled)

	// 社区源更新清单新增 rsshub + 重启清缓存：补装前 AddInstalledBundle 应刷新快照合并出 2 个成员。
	rawMu.Lock()
	rawBody = `{"id":"starter","name":"社区组合","description":"社区发现的组合","author":"alice","plugins":[{"url":"`+regURL+`#bark"},{"url":"`+regURL+`#rsshub"}]}`
	rawMu.Unlock()
	env.rebuildService(t)
	added, err := env.manager(t).AddInstalledBundle(ctx, "alice/demo")
	require.NoError(t, err)
	require.True(t, added.BundleInstalled)
	require.Len(t, added.Plugins, 2, "补装前应合入社区源新增成员")
	require.Equal(t, regURL+"#rsshub", added.Plugins[1].URL)
}

// TestLegacyDefaultBundle_CleanupOnStartup 旧版本遗留的内置默认包记录与处理标记在升级后被清理：
// 已装插件保留，不再自动安装任何包；清理幂等。
func TestLegacyDefaultBundle_CleanupOnStartup(t *testing.T) {
	fx := newBundleMarketFixture(t)
	fx.addPlugin(t, "bark", "1.0.0", nil, nil)
	env := newPersistentBundleEnv(t, fx, nil)
	ctx := context.Background()
	_, err := env.mkt.InstallFromMarket(ctx, "bark", "")
	require.NoError(t, err)

	// 模拟旧版本遗留：内置默认包安装记录 + 处理标记。
	require.NoError(t, env.settings.Set(ctx, "market.installed_bundles",
		`[{"id":"builtin:starter","name":"开箱即用","members":[{"url":"https://example.com/r.json#bark"}]}]`))
	require.NoError(t, env.settings.Set(ctx, "plugin.default_bundle.handled", "1"))

	env.rebuildService(t) // 模拟重启：新服务首轮 Market 触发兼容清理
	items, err := env.mkt.Market(ctx)
	require.NoError(t, err)
	for _, it := range items {
		require.NotEqual(t, "builtin:starter", it.ID)
	}

	st, err := env.settings.Get(ctx, "plugin.default_bundle.handled")
	require.NoError(t, err)
	require.Nil(t, st, "旧处理标记应被删除")

	catalog, err := env.svc.Catalog(ctx)
	require.NoError(t, err)
	require.Len(t, catalog, 1, "已装插件 bark 应保留")
	require.Equal(t, "bark", catalog[0].ID)
}

// TestFreshInstance_NoDefaultBundleAutoInstall 新实例不自动安装任何包，也不存在内置默认包条目。
func TestFreshInstance_NoDefaultBundleAutoInstall(t *testing.T) {
	fx := newBundleMarketFixture(t)
	fx.addPlugin(t, "bark", "1.0.0", nil, nil)
	env := newPersistentBundleEnv(t, fx, nil)

	items, err := env.mkt.Market(context.Background())
	require.NoError(t, err)
	for _, it := range items {
		require.NotEqual(t, "builtin:starter", it.ID)
	}
	catalog, err := env.svc.Catalog(context.Background())
	require.NoError(t, err)
	require.Empty(t, catalog, "新实例不应自动安装任何插件")
}

// TestBundleMemberResolution_CrossRepoAndDegradation 包成员可跨仓库引用：官方包引用第三方 registry，
// 成员条目 tier/source 按来源实时判定；单个成员找不到 / 拉取失败只标该成员，不影响其它成员。
func TestBundleMemberResolution_CrossRepoAndDegradation(t *testing.T) {
	fx := newBundleMarketFixture(t)
	fx.addPlugin(t, "bark", "1.0.0", nil, nil)
	fx.addPlugin(t, "shared", "2.0.0", nil, nil)
	third := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/pkg/shared.zip" {
			_, _ = w.Write(fx.plugins["shared"].pkg)
			return
		}
		_, _ = w.Write([]byte(`{"version":1,"plugins":[{"id":"shared","name":"第三方共享","version":"2.0.0","platforms":{}}]}`))
	}))
	defer third.Close()

	fx.setBundles([]map[string]any{{
		"id":   "combo",
		"name": "组合",
		"plugins": []any{
			map[string]any{"url": third.URL + "#shared"},
			map[string]any{"url": third.URL + "#missing"},
		},
	}})
	env := newPersistentBundleEnv(t, fx, nil)

	items, err := env.mkt.Market(context.Background())
	require.NoError(t, err)
	var bundle *service.MarketItem
	for i := range items {
		if items[i].ID == "combo" {
			bundle = &items[i]
		}
	}
	require.NotNil(t, bundle)
	require.Len(t, bundle.Plugins, 2)

	ok := bundle.Plugins[0]
	require.NotNil(t, ok.Plugin)
	require.Equal(t, "shared", ok.Plugin.ID)
	require.Equal(t, "community", ok.Plugin.Tier)
	require.Equal(t, third.URL, ok.Plugin.Source)

	bad := bundle.Plugins[1]
	require.Nil(t, bad.Plugin)
	require.NotEmpty(t, bad.Error)
}

// TestInstallFromMarketSource_PicksSourceEntry 同 id 不同来源：指定 source 只从该 registry 定位条目，
// tier 按官方源匹配实时判定，安装记录 Source 写该来源；不带来源保持旧行为。
func TestInstallFromMarketSource_PicksSourceEntry(t *testing.T) {
	fx := newBundleMarketFixture(t)
	fx.addPlugin(t, "shared", "2.0.0", nil, nil)
	pkg := fx.plugins["shared"].pkg
	sum := sha256.Sum256(pkg)
	var third *httptest.Server
	third = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/pkg/shared.zip" {
			_, _ = w.Write(pkg)
			return
		}
		entry := map[string]any{
			"id": "shared", "name": "第三方共享", "version": "2.0.0",
			"platforms": map[string]any{platformKey(): map[string]any{
				"url": third.URL + "/pkg/shared.zip", "size": len(pkg),
				"sha256": hex.EncodeToString(sum[:]),
			}},
		}
		body, _ := json.Marshal(map[string]any{"version": 1, "plugins": []any{entry}})
		_, _ = w.Write(body)
	}))
	defer third.Close()

	env := newPersistentBundleEnv(t, fx, nil)
	ctx := context.Background()

	// 指定第三方来源：装 2.0.0，来源记 third.URL，tier 归 community。
	catalog, err := env.mkt.InstallFromMarketSource(ctx, "shared", "", third.URL)
	require.NoError(t, err)
	var shared *plugin.CatalogItem
	for i := range catalog {
		if catalog[i].ID == "shared" {
			shared = &catalog[i]
		}
	}
	require.NotNil(t, shared)
	require.Equal(t, "2.0.0", shared.Version)
	require.Equal(t, third.URL, shared.Source)
	require.Equal(t, "community", shared.Tier)

	// 同一来源重复安装同版本：允许（不触发降级拦截）。
	_, err = env.mkt.InstallFromMarketSource(ctx, "shared", "2.0.0", third.URL)
	require.NoError(t, err)
}

// TestMarket_DiscoversCommunityBundles 社区 topic 仓同时探测 registry.json 的 bundles[] 与仓库根 bundle.json，
// 社区包直接进入发现列表；同仓两条路径去重为一个条目。
func TestMarket_DiscoversCommunityBundles(t *testing.T) {
	fx := newBundleMarketFixture(t)
	fx.addPlugin(t, "bark", "1.0.0", nil, nil)
	rawSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/alice/demo/main/registry.json":
			_, _ = w.Write([]byte(`{"version":1,"plugins":[],"bundles":[{"id":"reg-combo","name":"源内组合","plugins":[{"url":"` + fx.server.URL + `#bark"}]}]}`))
		case "/alice/demo/main/bundle.json":
			_, _ = w.Write([]byte(`{"id":"root-combo","name":"根包","plugins":[{"url":"` + fx.server.URL + `#bark"}]}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer rawSrv.Close()
	topic := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte(`{"items":[{"full_name":"alice/demo","name":"demo","default_branch":"main"}]}`))
	}))
	defer topic.Close()

	env := newPersistentBundleEnv(t, fx, nil)
	env.topicURL = topic.URL + "/topics/krss-plugin"
	env.rawBase = rawSrv.URL + "/"
	env.rebuildService(t)

	items, err := env.mkt.Market(context.Background())
	require.NoError(t, err)
	var ids []string
	for _, it := range items {
		if it.Kind == "bundle" {
			ids = append(ids, it.ID)
		}
	}
	require.Contains(t, ids, "alice/demo", "根 bundle.json 包应进入发现列表")
	require.GreaterOrEqual(t, len(ids), 2, "registry bundles[] 与根 bundle.json 两条路径都应被探测到")
}
